#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""只读导出《22血战·推副将》三维胜率统计报表或结构化 JSON（供服主查账与未来 AI 跑局项目对接）。"""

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


def load_bucket_from_sqlite(db_path: Path, bucket_key: str) -> dict | None:
    if not db_path.exists():
        raise FileNotFoundError(f"未找到数据库文件: {db_path}")

    uri = f"file:{db_path.resolve().as_posix()}?mode=ro"
    conn = sqlite3.connect(uri, uri=True)
    try:
        cur = conn.cursor()
        tables = {
            row[0]
            for row in cur.execute(
                "SELECT name FROM sqlite_master WHERE type='table'"
            ).fetchall()
        }
        table_name = None
        for candidate in ("globalSaves", "global_save_state", "globalSaveState"):
            if candidate in tables:
                table_name = candidate
                break
        if table_name is None:
            raise RuntimeError("数据库中未找到 globalSaves / global_save_state 表")

        cols = [row[1] for row in cur.execute(f"PRAGMA table_info({table_name})").fetchall()]
        if "uid" in cols and "key" in cols and "data" in cols:
            row = cur.execute(
                f"SELECT data FROM {table_name} WHERE uid = 0 AND key = ?",
                (bucket_key,),
            ).fetchone()
        else:
            key_col = "key" if "key" in cols else cols[0]
            val_col = "value" if "value" in cols else ("data" if "data" in cols else cols[1])
            row = cur.execute(
                f"SELECT {val_col} FROM {table_name} WHERE {key_col} = ?",
                (bucket_key,),
            ).fetchone()
        if not row or not row[0]:
            return None
        raw_val = row[0]
        if isinstance(raw_val, (bytes, bytearray, memoryview)):
            raw_val = bytes(raw_val).decode("utf-8")
        return json.loads(raw_val)
    finally:
        conn.close()


def build_report(state: dict, bucket_key: str, pool_name: str, sort_by: str, min_appear: int) -> dict:
    pools = state.get("pools") or {}
    pool = pools.get(pool_name) or {}
    matches = int(pool.get("matches") or 0)
    cool_wins = int(pool.get("cool_wins") or 0)
    warm_wins = int(pool.get("warm_wins") or 0)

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
        "updated_at": updated_at,
        "updated_str": updated_str,
        "matches": matches,
        "cool_wins": cool_wins,
        "warm_wins": warm_wins,
        "cool_win_rate": (cool_wins / matches) if matches > 0 else 0.0,
        "warm_win_rate": (warm_wins / matches) if matches > 0 else 0.0,
        "generals": rows,
    }


def render_markdown(report: dict) -> str:
    lines = [
        f"# 22血战·推副将 统计报表 (`{report['bucket']}` / `{report['pool']}`)",
        "",
        f"- 更新时间：{report['updated_str']}",
        f"- 有效场次：**{report['matches']}**",
        f"- 阵营胜率：冷方 {report['cool_wins']} 胜 ({report['cool_win_rate'] * 100:.1f}%) / "
        f"暖方 {report['warm_wins']} 胜 ({report['warm_win_rate'] * 100:.1f}%)",
        "",
        "| 武将代码 | 出现 | 留主 | 推副 | 推副率 | 主登场 | 主胜 | 主胜率 | 副佩戴 | 副胜 | 副胜率 |",
        "| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |",
    ]
    for r in report["generals"]:
        lines.append(
            f"| `{r['general']}` | {r['appear']} | {r['kept_main']} | {r['pushed_deputy']} | "
            f"{r['push_rate'] * 100:.1f}% | {r['main_debut']} | {r['main_win']} | "
            f"{r['main_win_rate'] * 100:.1f}% | {r['deputy_bind']} | {r['deputy_win']} | "
            f"{r['deputy_win_rate'] * 100:.1f}% |"
        )
    if not report["generals"]:
        lines.append("| *(暂无满足条件的武将记录)* | 0 | 0 | 0 | 0.0% | 0 | 0 | 0.0% | 0 | 0 | 0.0% |")
    return "\n".join(lines)


def main() -> int:
    parser = argparse.ArgumentParser(description="只读导出 22血战·推副将 三维胜率统计")
    parser.add_argument("--db", default="./server/game.db", help="game.db 路径")
    parser.add_argument("--bucket", choices=list(BUCKETS.keys()), default="human", help="统计桶")
    parser.add_argument("--pool", choices=["official", "free"], default="official", help="将池子桶")
    parser.add_argument(
        "--sort",
        choices=["push_rate", "main_win_rate", "deputy_win_rate", "appear"],
        default="push_rate",
        help="排序指标",
    )
    parser.add_argument("--min-appear", type=int, default=1, help="最小出现次数过滤")
    parser.add_argument("--json", action="store_true", help="输出结构化 JSON")
    args = parser.parse_args()

    bucket_key = BUCKETS[args.bucket]
    try:
        state = load_bucket_from_sqlite(Path(args.db), bucket_key)
    except Exception as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1

    if state is None:
        if args.json:
            print(json.dumps({"bucket": bucket_key, "pool": args.pool, "matches": 0, "generals": []}, ensure_ascii=False, indent=2))
        else:
            print(f"未找到统计桶 `{bucket_key}` 的数据记录。")
        return 0

    report = build_report(state, bucket_key, args.pool, args.sort, args.min_appear)
    if args.json:
        print(json.dumps(report, ensure_ascii=False, indent=2))
    else:
        print(render_markdown(report))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
