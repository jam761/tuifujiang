// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Layouts
import Fk
import Fk.Components.Common
import LunarLtk
import LunarLtk.Components
import LunarLtk.Pages.Popups

GraphicsBox {
  id: root

  property var state: ({})
  property int selfId: 0
  property bool replied: false

  width: Math.min(roomScene.width * 0.86, 720)
  height: Math.min(roomScene.height * 0.72, 390)

  title.text: Lua.tr("tfj_ts_title")

  function normalizePayload(d) {
    if (d === undefined || d === null) return null;
    if (typeof d === "string") {
      try { return JSON.parse(d); } catch (e) { return null; }
    }
    if (Array.isArray(d)) {
      if (d.length === 0) return null;
      if (typeof d[0] === "string") {
        try { return JSON.parse(d.join(",")); } catch (e) { return null; }
      }
      return d;
    }
    return d;
  }

  function playerInfo(pid) {
    const players = root.state.players ?? [];
    for (let i = 0; i < players.length; i++) {
      if (Number(players[i].id) === Number(pid)) return players[i];
    }
    return { id: pid, screenName: String(pid), avatar: "" };
  }

  function selfSide() {
    const map = root.state.side_by_player ?? {};
    return map[String(root.selfId)] ?? "";
  }

  function selfReady() {
    const ready = root.state.ready ?? {};
    return !!ready[String(root.selfId)];
  }

  function sideList(side) {
    return root.state[side] ?? [];
  }

  function syncState(nextState) {
    root.state = nextState ?? ({});
    if (root.state.message && Number(root.state.message_to ?? 0) === Number(root.selfId)) {
      App.showToast(Ltk.processPrompt(root.state.message));
    }
    if (root.state.phase === "done" && !root.replied) {
      root.replied = true;
      close();
      Ltk.roomModel.deActivate();
      ClientInstance.replyToServer("", "done");
    }
  }

  RowLayout {
    anchors.fill: parent
    anchors.margins: 24
    anchors.topMargin: 38
    spacing: 18

    SideColumn {
      Layout.fillWidth: true
      Layout.fillHeight: true
      side: "team_a"
      titleText: Lua.tr("tfj_ts_team_1")
      accent: "#FFFFFF"
    }

    SideColumn {
      Layout.fillWidth: true
      Layout.fillHeight: true
      side: "team_b"
      titleText: Lua.tr("tfj_ts_team_2")
      accent: "#FFFFFF"
    }
  }

  component SideColumn: Rectangle {
    required property string side
    required property string titleText
    required property color accent

    radius: 6
    color: "#24282D"
    border.width: root.selfSide() === side ? 2 : 1
    border.color: root.selfSide() === side ? "#E8C56E" : "#4A5058"

    ColumnLayout {
      anchors.fill: parent
      anchors.margins: 14
      spacing: 12

      Rectangle {
        Layout.fillWidth: true
        height: 38
        radius: 4
        color: accent

        Text {
          anchors.centerIn: parent
          text: titleText
          color: "white"
          font.family: Config.libianName
          font.pixelSize: 22
          style: Text.Outline
          styleColor: "#000000"
        }
      }

      Repeater {
        model: root.state.max_per_side ?? 2

        Rectangle {
          Layout.fillWidth: true
          height: 68
          radius: 5
          color: "#1B1F24"
          border.width: 1
          border.color: ready ? "#5E9E63" : "#3F4650"

          property var ids: root.sideList(side)
          property int pid: Number(ids[index] ?? 0)
          property var info: root.playerInfo(pid)
          property bool occupied: pid !== 0
          property bool ready: occupied && !!(root.state.ready ?? ({}))[String(pid)]

          RowLayout {
            anchors.fill: parent
            anchors.margins: 10
            spacing: 10

            Rectangle {
              width: 42
              height: 42
              radius: 4
              color: (occupied && info.avatar !== "") ? accent : "#30363D"

              Avatar {
                anchors.fill: parent
                general: info.avatar
                visible: occupied && info.avatar !== ""
              }

              Text {
                anchors.centerIn: parent
                text: "+"
                color: "white"
                font.pixelSize: 18
                font.bold: true
                visible: !occupied || info.avatar === ""
              }
            }

            ColumnLayout {
              Layout.fillWidth: true
              spacing: 3

              Text {
                Layout.fillWidth: true
                text: occupied ? info.screenName : Lua.tr("tfj_ts_empty_slot")
                color: occupied ? "white" : "#AEB6C0"
                font.pixelSize: 16
                elide: Text.ElideRight
              }

              Text {
                Layout.fillWidth: true
                text: ready ? Lua.tr("tfj_ts_ready") : (occupied ? Lua.tr("tfj_ts_not_ready") : "")
                color: ready ? "#8DDA91" : "#D2B66B"
                font.pixelSize: 13
                elide: Text.ElideRight
              }
            }
          }
        }
      }

      Item { Layout.fillHeight: true }

      RowLayout {
        Layout.fillWidth: true
        Layout.preferredHeight: 36
        height: 36
        spacing: 8

        Item {
          Layout.fillWidth: true
          Layout.preferredWidth: 1
          Layout.minimumWidth: 0
          Layout.preferredHeight: 36
          height: 36

          MetroButton {
            anchors.fill: parent
            text: root.selfSide() === side ? Lua.tr("tfj_ts_leave_side") : Lua.tr("tfj_ts_join_side")
            enabled: !root.selfReady()
            onClicked: {
              if (root.selfSide() === side) {
                ClientInstance.notifyServer("PushRequest", "updatemini,leave");
              } else {
                ClientInstance.notifyServer("PushRequest", "updatemini,join," + side);
              }
            }
          }
        }

        Item {
          Layout.fillWidth: true
          Layout.preferredWidth: 1
          Layout.minimumWidth: 0
          Layout.preferredHeight: 36
          height: 36

          MetroButton {
            anchors.fill: parent
            text: root.selfReady() && root.selfSide() === side ? Lua.tr("Cancel") : Lua.tr("OK")
            enabled: root.selfSide() === side
            onClicked: {
              if (root.selfReady()) {
                ClientInstance.notifyServer("PushRequest", "updatemini,unready");
              } else {
                ClientInstance.notifyServer("PushRequest", "updatemini,ready");
              }
            }
          }
        }
      }
    }
  }

  function loadData(data) {
    root.selfId = Number(Self.id);
    syncState(data);
  }

  function updateData(data) {
    if (data === "" || (Array.isArray(data) && data.length === 0)) {
      if (!root.replied) {
        root.replied = true;
        close();
        Ltk.roomModel.deActivate();
        ClientInstance.replyToServer("", "done");
      }
      return;
    }

    if (typeof data !== "string") return;
    const parts = data.split(",");
    if (parts[0] !== "sync") return;

    const payload = normalizePayload(parts.slice(1).join(","));
    if (!payload || payload.type !== "state") return;
    syncState(payload.state);
  }
}
