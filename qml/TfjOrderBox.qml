// SPDX-License-Identifier: GPL-3.0-or-later
pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import Fk
import LunarLtk
import LunarLtk.Components
import LunarLtk.Pages.Popups
import Fk.Components.Common

GraphicsBox {
  id: root

  property var generals: []
  property int selectedIndex: -1
  property string mode: "personal"
  property string customTitle: ""
  property string seatText: ""

  function slotLabel(idx, total, boxMode) {
    if (boxMode === "shared") {
      return Lua.tr("tfj_shared_slot") + " " + (idx + 1);
    }
    if (idx === 0) return Lua.tr("tfj_slot_1");
    if (idx === total - 1) return (idx + 1) + ". " + Lua.tr("tfj_slot_bottom");
    if (idx === 1) return Lua.tr("tfj_slot_2");
    return (idx + 1) + ". " + Lua.tr("tfj_slot_mid_other");
  }

  title.text: (root.seatText !== "" ? ("【" + root.seatText + "】") : "")
    + (root.customTitle !== "" ? Lua.tr(root.customTitle) : Lua.tr("#tfj_arrange_mains_title"))
  width: Math.max(photoRow.width + 80, 460)
  height: root.seatText !== "" ? 356 : 330

  Rectangle {
    id: seatBanner
    visible: root.seatText !== ""
    anchors.top: parent.top
    anchors.topMargin: 34
    anchors.horizontalCenter: parent.horizontalCenter
    width: Math.min(parent.width - 40, seatBannerText.implicitWidth + 28)
    height: 26
    radius: 13
    color: "#2C3E50"
    border.color: "#F3C86A"
    border.width: 1

    Text {
      id: seatBannerText
      anchors.centerIn: parent
      text: Lua.tr("tfj_current_seat_prefix") + root.seatText
      color: "#FFE39A"
      font.pixelSize: 13
      font.bold: true
    }
  }

  Row {
    id: photoRow
    anchors.top: parent.top
    anchors.topMargin: root.seatText !== "" ? 68 : 36
    anchors.horizontalCenter: parent.horizontalCenter
    spacing: root.generals.length >= 5 ? 8 : 14

    Repeater {
      model: root.generals

      Column {
        required property string modelData
        required property int index
        spacing: 6

        Rectangle {
          anchors.horizontalCenter: parent.horizontalCenter
          width: 96
          height: 24
          radius: 4
          color: index === 0 ? "#B8860B" : (index === root.generals.length - 1 ? "#2B6B84" : "#525866")
          border.color: index === 0 ? "#FFD76A" : (index === root.generals.length - 1 ? "#7CD4EE" : "#9AA3B2")
          border.width: 1

          Text {
            anchors.centerIn: parent
            text: root.slotLabel(index, root.generals.length, root.mode)
            color: "#FFFFFF"
            font.pixelSize: 12
            font.bold: true
          }
        }

        GeneralCardItem {
          dataModel: Ltk.createGeneralCardModel(modelData)
          selectable: true
          draggable: false
          chosenInBox: root.selectedIndex === index

          Behavior on scale {
            NumberAnimation { duration: 100 }
          }

          onClicked: {
            if (!selectable) return;
            if (root.selectedIndex === -1) {
              root.selectedIndex = index;
            } else if (root.selectedIndex === index) {
              root.selectedIndex = -1;
            } else {
              const arr = root.generals.slice();
              const tmp = arr[root.selectedIndex];
              arr[root.selectedIndex] = arr[index];
              arr[index] = tmp;
              root.selectedIndex = -1;
              root.generals = arr;
            }
          }
        }
      }
    }
  }

  Item {
    id: buttonArea
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.bottom: parent.bottom
    anchors.bottomMargin: 12
    height: 40

    MetroButton {
      anchors.centerIn: parent
      width: 140
      text: Lua.tr("OK")
      enabled: true

      onClicked: {
        root.close();
        Ltk.roomModel.deActivate();
        ClientInstance.replyToServer("", root.generals);
      }
    }
  }
}
