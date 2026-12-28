#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""只读导出《22血战·推副将》全维度统计（Schema v2）：大盘桶、个人排行榜与最近对局明细。"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import sqlite3
import sys
from pathlib import Path

BUCKETS = {
    "human": "tfj_stats_human_v1",
    "aisim": "tfj_stats_aisim_v1",
}
META_KEYS = {
    "human": ("tfj_match_meta_v1", "tfj_match_log_v1_"),
    "aisim": ("tfj_aisim_meta_v1", "tfj_aisim_log_v1_"),
}
PLAYER_STATS_KEY = "tfj_player_stats_v1"


def open_ro(db_path: Path) -> tuple[sqlite3.Connection, str, list[str]]:
    if not db_path.exists():
        raise FileNotFoundError(f"未找到数据库文件: {db_path}")
    uri = f"file:{db_path.resolve().as_posix()}?mode=ro"
    conn = sqlite3.connect(uri, uri=True)
    cur = conn.cursor()
    tables = {
        row[0]
        for row in cur.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall()
    }
    for candidate in ("globalSaves", "global_save_state", "globalSaveState"):
        if candidate in tables:
            cols = [row[1] for row in cur.execute(f"PRAGMA table_info({candidate})").fetchall()]
            return conn, candidate, cols
    conn.close()
    raise RuntimeError("数据库中未找到 globalSaves / global_save_state 表")


def decode_json_val(raw) -> dict | list | None:
    if not raw:
        return None
    if isinstance(raw, (bytes, bytearray, memoryview)):
        raw = bytes(raw).decode("utf-8")
    return json.loads(raw)


def load_key(conn: sqlite3.Connection, table_name: str, cols: list[str], key: str, uid: int = 0):
    cur = conn.cursor()
    if "uid" in cols and "key" in cols and "data" in cols:
        row = cur.execute(
            f"SELECT data FROM {table_name} WHERE uid = ? AND key = ?",
            (uid, key),
        ).fetchone()
    else:
        key_col = "key" if "key" in cols else cols[0]
        val_col = "value" if "value" in cols else ("data" if "data" in cols else cols[1])
        row = cur.execute(
            f"SELECT {val_col} FROM {table_name} WHERE {key_col} = ?",
            (key,),
        ).fetchone()
    return decode_json_val(row[0]) if row else None


def load_players(conn: sqlite3.Connection, table_name: str, cols: list[str]) -> list[dict]:
    if not ("uid" in cols and "key" in cols and "data" in cols):
        return []
    cur = conn.cursor()
    rows = cur.execute(
        f"SELECT uid, data FROM {table_name} WHERE uid > 0 AND key = ?",
        (PLAYER_STATS_KEY,),
    ).fetchall()
    out = []
    for uid, raw in rows:
        obj = decode_json_val(raw)
        if not isinstance(obj, dict):
            continue
        matches = int(obj.get("matches") or 0)
        wins = int(obj.get("wins") or 0)
        cool_m = int(obj.get("cool_matches") or 0)
        cool_w = int(obj.get("cool_wins") or 0)
        warm_m = int(obj.get("warm_matches") or 0)
        warm_w = int(obj.get("warm_wins") or 0)
        out.append(
            {
                "uid": int(uid),
                "screen_name": str(obj.get("screen_name") or uid),
                "matches": matches,
                "wins": wins,
                "losses": int(obj.get("losses") or 0),
                "win_rate": (wins / matches) if matches > 0 else 0.0,
                "cool_win_rate": (cool_w / cool_m) if cool_m > 0 else 0.0,
                "warm_win_rate": (warm_w / warm_m) if warm_m > 0 else 0.0,
                "max_win_streak": int(obj.get("max_win_streak") or 0),
                "total_duration": int(obj.get("total_duration") or 0),
                "borrow_count": int(obj.get("borrow_count") or 0),
                "last_play_time": str(obj.get("last_play_time") or ""),
            }
        )
    out.sort(key=lambda r: (r["win_rate"], r["matches"]), reverse=True)
    return out


def load_recent_matches(conn: sqlite3.Connection, table_name: str, cols: list[str], bucket: str, limit: int) -> list[dict]:
    meta_key, prefix = META_KEYS[bucket]
    meta = load_key(conn, table_name, cols, meta_key, 0)
    if not isinstance(meta, dict):
        return []
    page = int(meta.get("page") or 1)
    collected: list[dict] = []
    while page >= 1 and len(collected) < limit:
        page_list = load_key(conn, table_name, cols, f"{prefix}{page}", 0)
        if isinstance(page_list, list):
            for rec in reversed(page_list):
                collected.append(rec)
                if len(collected) >= limit:
                    break
        page -= 1
    return collected


def build_report(state: dict, bucket_key: str, pool_name: str, sort_by: str, min_appear: int) -> dict:
    pool = (state.get("pools") or {}).get(pool_name) or {}
    matches = int(pool.get("matches") or 0)
    cool_wins = int(pool.get("cool_wins") or 0)
    warm_wins = int(pool.get("warm_wins") or 0)
    total_dur = int(pool.get("total_duration") or 0)

    rows = []
    for gname, g in (pool.get("generals") or {}).items():
        appear = int(g.get("appear") or 0)
        if appear < min_appear:
            continue
        kept_main = int(g.get("kept_main") or 0)
        pushed_deputy = int(g.get("pushed_deputy") or 0)
        main_debut = int(g.get("main_debut") or 0)
        main_win = int(g.get("main_win") or 0)
        deputy_bind = int(g.get("deputy_bind") or 0)
        deputy_win = int(g.get("deputy_win") or 0)
        starter_c = int(g.get("starter_count") or 0)
        starter_w = int(g.get("starter_win") or 0)
        rsv_c = int(g.get("reserve_debut") or 0)
        rsv_w = int(g.get("reserve_win") or 0)

        rows.append(
            {
                "general": gname,
                "appear": appear,
                "kept_main": kept_main,
                "pushed_deputy": pushed_deputy,
                "main_debut": main_debut,
                "main_win": main_win,
                "deputy_bind": deputy_bind,
                "deputy_win": deputy_win,
                "starter_count": starter_c,
                "starter_win_rate": (starter_w / starter_c) if starter_c > 0 else 0.0,
                "reserve_debut": rsv_c,
                "reserve_win_rate": (rsv_w / rsv_c) if rsv_c > 0 else 0.0,
                "survive_count": int(g.get("survive_count") or 0),
                "push_rate": (pushed_deputy / appear) if appear > 0 else 0.0,
                "main_win_rate": (main_win / main_debut) if main_debut > 0 else 0.0,
                "deputy_win_rate": (deputy_win / deputy_bind) if deputy_bind > 0 else 0.0,
            }
        )

    rows.sort(key=lambda r: (r[sort_by], r["appear"]), reverse=True)
    updated_at = state.get("updated_at")
    updated_str = (
        dt.datetime.fromtimestamp(int(updated_at)).strftime("%Y-%m-%d %H:%M:%S")
        if updated_at
        else "未知"
    )

    return {
        "bucket": bucket_key,
        "pool": pool_name,
        "schema_version": state.get("schema_version", 1),
        "updated_str": updated_str,
        "matches": matches,
        "last_match_id": int(pool.get("last_match_id") or 0),
        "last_match_time": str(pool.get("last_match_time") or ""),
        "avg_duration": (total_dur / matches) if matches > 0 else 0.0,
        "min_duration": int(pool.get("min_duration") or 0),
        "max_duration": int(pool.get("max_duration") or 0),
        "cool_wins": cool_wins,
        "warm_wins": warm_wins,
        "cool_win_rate": (cool_wins / matches) if matches > 0 else 0.0,
        "warm_win_rate": (warm_wins / matches) if matches > 0 else 0.0,
        "seat_stats": pool.get("seat_stats") or {},
        "generals": rows,
    }


def render_overview(report: dict) -> str:
    lines = [
        f"# 22血战·推副将 统计报表 (`{report['bucket']}` / `{report['pool']}`, v{report['schema_version']})",
        "",
        f"- 更新时间：{report['updated_str']}（最新对局 #{report['last_match_id']} {report['last_match_time']}）",
        f"- 有效场次：**{report['matches']}** | 时长：均 {report['avg_duration']:.0f}s（最短 {report['min_duration']}s / 最长 {report['max_duration']}s）",
        f"- 颜色胜率：冷方 {report['cool_wins']} 胜 ({report['cool_win_rate'] * 100:.1f}%) / 暖方 {report['warm_wins']} 胜 ({report['warm_win_rate'] * 100:.1f}%)",
        "",
        "| 武将代码 | 出现 | 推副率 | 主登场 | 主胜率 | 首发胜率 | 替补胜率 | 副佩戴 | 副胜率 | 存活 |",
        "| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |",
    ]
    for r in report["generals"]:
        lines.append(
            f"| `{r['general']}` | {r['appear']} | {r['push_rate'] * 100:.1f}% | "
            f"{r['main_debut']} | {r['main_win_rate'] * 100:.1f}% | "
            f"{r['starter_win_rate'] * 100:.1f}% | {r['reserve_win_rate'] * 100:.1f}% | "
            f"{r['deputy_bind']} | {r['deputy_win_rate'] * 100:.1f}% | {r['survive_count']} |"
        )
    if not report["generals"]:
        lines.append("| *(暂无记录)* | 0 | 0.0% | 0 | 0.0% | 0.0% | 0.0% | 0 | 0.0% | 0 |")
    return "\n".join(lines)


def main() -> int:
    parser = argparse.ArgumentParser(description="只读导出 22血战·推副将 Schema v2 全维度统计")
    parser.add_argument("--db", default="./server/game.db", help="game.db 路径")
    parser.add_argument("--bucket", choices=list(BUCKETS.keys()), default="human")
    parser.add_argument("--pool", choices=["official", "free"], default="official")
    parser.add_argument("--sort", choices=["push_rate", "main_win_rate", "deputy_win_rate", "appear"], default="push_rate")
    parser.add_argument("--min-appear", type=int, default=1)
    parser.add_argument("--players", action="store_true", help="导出全服玩家个人胜率排行")
    parser.add_argument("--recent", type=int, default=0, help="导出最近 N 局对局明细")
    parser.add_argument("--json", action="store_true", help="输出结构化 JSON")
    args = parser.parse_args()

    try:
        conn, table_name, cols = open_ro(Path(args.db))
    except Exception as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1

    try:
        if args.players:
            players = load_players(conn, table_name, cols)
            if args.json:
                print(json.dumps({"players": players}, ensure_ascii=False, indent=2))
            else:
                print("# 22血战·推副将 玩家个人胜率榜\n")
                print("| UID | 昵称 | 场次 | 胜 | 负 | 胜率 | 冷胜率 | 暖胜率 | 最高连胜 | 借命 | 最近对局 |")
                print("| ---: | :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | :--- |")
                for p in players:
                    print(
                        f"| {p['uid']} | {p['screen_name']} | {p['matches']} | {p['wins']} | {p['losses']} | "
                        f"{p['win_rate'] * 100:.1f}% | {p['cool_win_rate'] * 100:.1f}% | "
                        f"{p['warm_win_rate'] * 100:.1f}% | {p['max_win_streak']} | {p['borrow_count']} | {p['last_play_time']} |"
                    )
            return 0

        if args.recent > 0:
            recs = load_recent_matches(conn, table_name, cols, args.bucket, args.recent)
            if args.json:
                print(json.dumps({"recent_matches": recs}, ensure_ascii=False, indent=2))
            else:
                print(f"# 最近 {len(recs)} 局对局明细 (`{args.bucket}`)\n")
                for m in recs:
                    score = m.get("score") or [0, 0]
                    names = ", ".join(
                        f"{s.get('seat')}号:{s.get('name')}({s.get('pid')})"
                        for s in (m.get("seats") or [])
                        if isinstance(s, dict)
                    )
                    print(
                        f"- **#{m.get('id')}** `{m.get('time')}` | 时长 {m.get('duration')}s | "
                        f"胜方 `{m.get('win_team')}` (冷{score[0]}:暖{score[1]}) | 池 `{m.get('pool')}` | {names}"
                    )
            return 0

        bucket_key = BUCKETS[args.bucket]
        state = load_key(conn, table_name, cols, bucket_key, 0)
        if not isinstance(state, dict):
            if args.json:
                print(json.dumps({"bucket": bucket_key, "pool": args.pool, "matches": 0, "generals": []}, ensure_ascii=False, indent=2))
            else:
                print(f"未找到统计桶 `{bucket_key}` 的数据记录。")
            return 0

        report = build_report(state, bucket_key, args.pool, args.sort, args.min_appear)
        if args.json:
            print(json.dumps(report, ensure_ascii=False, indent=2))
        else:
            print(render_overview(report))
        return 0
    finally:
        conn.close()


if __name__ == "__main__":
    raise SystemExit(main())
