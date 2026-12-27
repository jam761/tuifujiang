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

  title.text: Lua.tr("#tfj_arrange_mains_title")
  width: Math.max(photoRow.width + 80, 420)
  height: 330

  Row {
    id: photoRow
    anchors.top: parent.top
    anchors.topMargin: 36
    anchors.horizontalCenter: parent.horizontalCenter
    spacing: 14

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
          color: index === 0 ? "#B8860B" : (index === 2 ? "#2B6B84" : "#525866")
          border.color: index === 0 ? "#FFD76A" : (index === 2 ? "#7CD4EE" : "#9AA3B2")
          border.width: 1

          Text {
            anchors.centerIn: parent
            text: index === 0 ? Lua.tr("tfj_slot_1") : (index === 1 ? Lua.tr("tfj_slot_2") : Lua.tr("tfj_slot_3"))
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
