import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// A Bob-style translation overlay: press the shortcut, whatever is selected is
// translated, or paste into the box and press Enter. Backed by any
// OpenAI-compatible /chat/completions endpoint.
Item {
  id: root

  property var shell: null
  property var manifest: null
  property bool opened: false
  // Pinned: the card stays on screen, ignores clicks outside it and lets other
  // windows take the keyboard focus.
  property bool pinned: false

  readonly property string pluginDir: manifest && manifest.__sourceDir
    ? String(manifest.__sourceDir)
    : Quickshell.env("HOME") + "/.config/omarchy/plugins/zernel.translate"
  readonly property string configPath: Quickshell.env("HOME") + "/.config/omarchy/translate.json"

  property var config: ({})
  property bool configLoaded: false
  property bool pendingTranslate: false
  property int requestSeq: 0
  property double startedAt: 0

  property string page: "translate"   // "translate" | "settings"
  property string sourceText: ""
  property string resultText: ""
  property string errorText: ""
  property bool loading: false
  property string direction: "auto"    // "auto" | "en" | "zh" (target language)
  property double lastMs: 0
  property bool copied: false

  property string draftBaseUrl: ""
  property string draftApiKey: ""
  property string draftModel: ""
  property string draftPrompt: ""
  property string draftTemperature: "0.2"
  property string settingsError: ""

  readonly property color foreground: Commons.Color.menu.text
  readonly property color background: Commons.Color.menu.background
  readonly property color borderColor: Commons.Color.menu.border
  readonly property color scrim: Commons.Color.menu.scrim
  readonly property color accent: Commons.Color.accent
  readonly property color dim: Qt.darker(foreground, 1.7)
  readonly property color fieldFill: Style.controlFill(false, false, foreground, accent)
  readonly property string fontFamily: Style.font.menuFamily
  readonly property var cardBorder: Border.surfaceSpec("menu", "border", borderColor, Math.max(1, Style.space(2)))
  readonly property int cardWidth: Math.min(Style.space(page === "settings" ? 600 : 520), panel.width - Style.gapsOut * 2)
  readonly property int cardHeight: Math.min(Style.space(page === "settings" ? 470 : 410), panel.height - Style.gapsOut * 2)
  readonly property real contentMargin: Style.spacing.panelPadding

  // "auto" means: Chinese input goes to English, anything else goes to Chinese.
  readonly property string effectiveDirection: direction === "auto"
    ? (/[\u3400-\u9fff]/.test(sourceText) ? "en" : "zh")
    : direction
  readonly property string directionLabel: direction === "auto"
    ? (sourceText.trim().length === 0 ? "自动识别" : (effectiveDirection === "en" ? "自动 · 中 → EN" : "自动 · EN → 中"))
    : (direction === "en" ? "固定 · 中 → EN" : "固定 · EN → 中")

  readonly property string statusText: {
    if (errorText) return errorText
    if (loading) return "翻译中…"
    if (resultText) return (lastMs > 0 ? (lastMs / 1000).toFixed(1) + "s · " : "") + config.model
    return sourceText.trim().length > 0 ? "Enter 翻译" : ""
  }

  // ---------------------------------------------------------------- lifecycle

  function open(payloadJson) {
    var payload = ({})
    try { payload = JSON.parse(String(payloadJson || "{}")) } catch (e) { payload = ({}) }

    opened = true
    pinned = payload.pinned === true
    page = "translate"
    resultText = ""
    errorText = ""
    settingsError = ""
    loading = false
    copied = false
    lastMs = 0
    requestSeq += 1
    direction = config.target || "auto"

    if (!configLoaded) loadConfig()

    if (payload.mode === "new") {
      setSource("")
      focusInput()
      return
    }
    if (payload.mode === "settings") {
      openSettings()
      return
    }
    if (typeof payload.text === "string" && payload.text.length > 0) {
      setSource(payload.text)
      focusInput()
      translate()
      return
    }

    // Bob's default: translate the current selection. With nothing selected,
    // open an empty box ready for a paste.
    setSource("")
    focusInput()
    primaryProc.running = true
  }

  function close() {
    opened = false
    pinned = false
    requestSeq += 1
  }

  function dismiss() {
    opened = false
    pinned = false
    requestSeq += 1
    if (shell && typeof shell.hide === "function")
      shell.hide(manifest && manifest.id ? manifest.id : "zernel.translate")
  }

  function togglePinned() {
    pinned = !pinned
    if (!pinned) focusInput()
  }

  function focusInput() {
    Qt.callLater(function() { input.forceActiveFocus() })
  }

  function setSource(value) {
    sourceText = String(value || "")
    if (input.text !== sourceText) input.text = sourceText
  }

  function cycleDirection() {
    if (direction === "auto") direction = "en"
    else if (direction === "en") direction = "zh"
    else direction = "auto"
  }

  function isLocalUrl(url) {
    return /^https?:\/\/(localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1\])(:|\/|$)/i.test(String(url || ""))
  }

  // The key and the text under translation travel with the request, so remote
  // endpoints must be HTTPS. Loopback services may use plain HTTP.
  function isSecureRemoteUrl(url) {
    return /^https:\/\//i.test(String(url || "")) || isLocalUrl(url)
  }

  // ------------------------------------------------------------------ config

  function normalizeConfig(raw) {
    var out = ({})
    for (var k in raw) out[k] = raw[k]
    out.baseUrl = String(raw.baseUrl || "https://api.openai.com/v1")
    out.apiKey = String(raw.apiKey || "")
    out.model = String(raw.model || "gpt-4o-mini")
    // null/empty = send no temperature at all, so reasoning models that only
    // accept their default keep working.
    var temp = raw.temperature
    if (temp === undefined || temp === null || String(temp).trim() === "") {
      out.temperature = null
    } else {
      var parsedTemp = Number(temp)
      out.temperature = isFinite(parsedTemp) ? parsedTemp : null
    }
    out.systemPrompt = String(raw.systemPrompt || "")
    out.timeout = Number(raw.timeout) || 60
    out.target = (raw.target === "en" || raw.target === "zh") ? raw.target : "auto"
    return out
  }

  function applyConfig(raw) {
    var parsed = ({})
    try { parsed = JSON.parse(String(raw || "{}")) } catch (e) { parsed = ({}) }
    config = normalizeConfig(parsed)
    configLoaded = true
    if (pendingTranslate) {
      pendingTranslate = false
      Qt.callLater(translate)
    }
  }

  function loadConfig() {
    configFile.reload()
  }

  function openSettings() {
    draftBaseUrl = config.baseUrl
    draftApiKey = config.apiKey
    draftModel = config.model
    draftPrompt = config.systemPrompt
    draftTemperature = (config.temperature === null || config.temperature === undefined) ? "" : String(config.temperature)
    settingsError = ""
    page = "settings"
    baseField.text = draftBaseUrl
    keyField.text = draftApiKey
    modelField.text = draftModel
    promptField.text = draftPrompt
    tempField.text = draftTemperature
    Qt.callLater(function() { baseField.forceActiveFocus() })
  }

  function saveSettings() {
    var baseUrl = draftBaseUrl.trim()
    if (!/^https?:\/\//i.test(baseUrl)) {
      settingsError = "接口地址必须以 http:// 或 https:// 开头"
      return
    }
    if (!isSecureRemoteUrl(baseUrl)) {
      settingsError = "远程接口必须使用 https://；本地服务可以用 http://"
      return
    }
    if (draftModel.trim().length === 0) {
      settingsError = "模型名不能为空"
      return
    }
    var tempText = draftTemperature.trim()
    var temp = null
    if (tempText.length > 0) {
      temp = Number(tempText)
      if (!isFinite(temp) || temp < 0 || temp > 2) {
        settingsError = "temperature 留空，或填 0 到 2 之间的数字"
        return
      }
    }

    var saved = normalizeConfig({
      baseUrl: baseUrl,
      apiKey: draftApiKey,
      model: draftModel.trim(),
      temperature: temp,
      systemPrompt: draftPrompt,
      timeout: config.timeout,
      target: direction
    })
    config = saved
    configLoaded = true
    settingsError = ""
    configFile.setText(JSON.stringify(saved, null, 2) + "\n")
    page = "translate"
    focusInput()
  }

  // --------------------------------------------------------------- translating

  function translate() {
    if (loading) return
    var text = sourceText.trim()
    if (text.length === 0) return
    if (!configLoaded) {
      pendingTranslate = true
      loadConfig()
      return
    }
    if (!isSecureRemoteUrl(config.baseUrl)) {
      openSettings()
      settingsError = "远程接口必须使用 https://；本地服务可以用 http://"
      return
    }
    if (config.apiKey.length === 0 && !isLocalUrl(config.baseUrl)) {
      openSettings()
      settingsError = "尚未配置 API：填好接口和密钥后再翻译。"
      return
    }

    errorText = ""
    resultText = ""
    lastMs = 0
    loading = true
    startedAt = Date.now()
    requestSeq += 1
    translateProc.requestSeq = requestSeq
    translateProc.environment = ({
      "TRANSLATE_CONFIG": configPath,
      "TRANSLATE_TEXT": text
    })
    translateProc.command = ["bash", pluginDir + "/translate.sh", "--to", direction]
    translateProc.running = true
  }

  function pasteClipboard() {
    clipboardProc.running = true
  }

  function copyResult() {
    if (resultText.length === 0) return
    // `--` keeps a translation that starts with "-" (a bullet list, for
    // instance) from being parsed as wl-copy options.
    Quickshell.execDetached(["wl-copy", "--", resultText])
    copied = true
    copiedTimer.restart()
  }

  // ------------------------------------------------------------------- files

  FileView {
    id: configFile
    path: root.configPath
    atomicWrites: true
    printErrors: false
    onLoaded: root.applyConfig(text())
    onLoadFailed: root.applyConfig("{}")
    onSaved: chmodProc.running = true
  }

  // Make sure the config exists before the first save, and keep the key file
  // private. FileView's atomic save lands with the ambient umask, so chmod runs
  // again after every save.
  Process {
    id: ensureConfig
    command: ["bash", "-c", "umask 077; d=\"$(dirname \"$1\")\"; mkdir -p \"$d\"; [ -e \"$1\" ] || : > \"$1\"; chmod 600 \"$1\"", "bash", root.configPath]
    onExited: root.loadConfig()
  }

  Process {
    id: chmodProc
    command: ["chmod", "600", root.configPath]
  }

  Component.onCompleted: ensureConfig.running = true

  // ---------------------------------------------------------------- clipboard

  Process {
    id: primaryProc
    command: ["wl-paste", "--primary", "--no-newline"]
    stdout: StdioCollector { id: primaryOut; waitForEnd: true }
    onExited: function(code) {
      if (!root.opened) return
      var text = code === 0 ? String(primaryOut.text || "") : ""
      // Never clobber something the user has already started typing.
      if (root.sourceText.length > 0) return
      if (text.trim().length > 0) {
        root.setSource(text.trim())
        root.focusInput()
        root.translate()
      }
    }
  }

  Process {
    id: clipboardProc
    command: ["wl-paste", "--no-newline"]
    stdout: StdioCollector { id: clipboardOut; waitForEnd: true }
    onExited: function(code) {
      if (code !== 0 || !root.opened) return
      var text = String(clipboardOut.text || "")
      if (text.length > 0) {
        root.setSource(text)
        root.focusInput()
      }
    }
  }

  // --------------------------------------------------------------- translator

  Process {
    id: translateProc
    property int requestSeq: 0
    stdinEnabled: false
    stdout: StdioCollector { id: translateOut; waitForEnd: true }
    stderr: StdioCollector { id: translateErr; waitForEnd: true }
    onExited: function(code) {
      if (translateProc.requestSeq !== root.requestSeq) return
      root.loading = false
      if (code === 0) {
        root.resultText = String(translateOut.text || "").trim()
        root.lastMs = Date.now() - root.startedAt
      } else {
        var message = String(translateErr.text || "").trim()
        root.errorText = message.length > 0 ? message : "翻译失败（退出码 " + code + "）"
      }
    }
  }

  Timer {
    id: copiedTimer
    interval: 1600
    onTriggered: root.copied = false
  }

  // --------------------------------------------------------------------- UI

  OverlayWindow {
    id: panel
    shown: root.opened
    // Pinned behaves like a sticky note: no scrim, and only the card is
    // clickable so the rest of the desktop keeps working.
    shownKeyboardFocus: root.pinned ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.Exclusive
    WlrLayershell.namespace: "omarchy-translate"

    mask: root.pinned ? pinnedRegion : null
    Region {
      id: pinnedRegion
      item: card
    }

    Rectangle {
      anchors.fill: parent
      color: root.pinned ? "transparent" : root.scrim
    }

    MouseArea {
      anchors.fill: parent
      enabled: !root.pinned
      onClicked: root.dismiss()
    }

    BorderSurface {
      id: card
      width: root.cardWidth
      height: root.cardHeight
      anchors.centerIn: parent
      radius: Style.cornerRadius
      color: root.background
      borderSpec: root.cardBorder
      padding: root.contentMargin

      // Keep clicks inside the card from reaching the dismiss scrim.
      MouseArea { anchors.fill: parent; onClicked: {} }

      Keys.onPressed: function(event) {
        if (event.key === Qt.Key_Escape) {
          if (root.page === "settings") root.page = "translate"
          else root.dismiss()
          event.accepted = true
        }
      }

      // ---------------------------------------------------- translate page
      ColumnLayout {
        anchors.fill: parent
        anchors.topMargin: card.contentTopInset
        anchors.rightMargin: card.contentRightInset
        anchors.bottomMargin: card.contentBottomInset
        anchors.leftMargin: card.contentLeftInset
        spacing: Style.spacing.md
        visible: root.page === "translate"

        RowLayout {
          Layout.fillWidth: true
          Layout.preferredHeight: Style.space(34)
          spacing: Style.spacing.sm

          Text {
            text: "译"
            color: root.accent
            font.family: root.fontFamily
            font.pixelSize: Style.font.display
            font.bold: true
          }

          Text {
            text: "翻译"
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.heading
          }

          Item { Layout.fillWidth: true }

          Button {
            text: root.pinned ? "已固定" : "固定"
            bordered: true
            selected: root.pinned
            fontSize: Style.font.caption
            tooltipText: root.pinned
              ? "取消固定：窗口恢复为点击外部关闭"
              : "固定窗口：切换焦点后仍然保留，可以边看边操作其他窗口"
            onClicked: root.togglePinned()
          }

          Button {
            text: root.directionLabel
            bordered: true
            fontSize: Style.font.caption
            tooltipText: "切换翻译方向：自动 / 固定中文 / 固定英文"
            onClicked: root.cycleDirection()
          }

          Button {
            text: "设置"
            bordered: true
            fontSize: Style.font.caption
            tooltipText: "配置 OpenAI 兼容接口"
            onClicked: root.openSettings()
          }
        }

        BorderSurface {
          Layout.fillWidth: true
          Layout.preferredHeight: Style.space(112)
          color: root.fieldFill
          borderSpec: Border.controlSpec("normal", root.foreground, root.accent)
          radius: Style.cornerRadius

          ScrollView {
            id: inputScroll
            anchors.fill: parent
            anchors.margins: Style.space(7)
            clip: true
            ScrollBar.vertical.policy: ScrollBar.AsNeeded

            TextArea {
              id: input
              width: inputScroll.availableWidth
              wrapMode: TextArea.Wrap
              selectByMouse: true
              persistentSelection: true
              placeholderText: "粘贴或输入要翻译的文字…"
              placeholderTextColor: root.dim
              color: root.foreground
              selectionColor: Style.selectionFillFor(root.foreground, root.accent, Commons.Color.urgent)
              selectedTextColor: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              background: null
              leftPadding: 0
              rightPadding: 0
              topPadding: 0
              bottomPadding: 0
              onTextChanged: if (root.sourceText !== text) root.sourceText = text
              Keys.onPressed: function(event) {
                if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                  if (event.modifiers & Qt.ControlModifier) {
                    root.copyResult()
                    event.accepted = true
                  } else if (!(event.modifiers & Qt.ShiftModifier)) {
                    root.translate()
                    event.accepted = true
                  }
                }
              }
            }
          }
        }

        RowLayout {
          Layout.fillWidth: true
          Layout.preferredHeight: Style.space(30)
          spacing: Style.spacing.sm

          Button {
            text: root.loading ? "翻译中…" : "翻译"
            bordered: true
            fontSize: Style.font.caption
            enabled: !root.loading
            onClicked: root.translate()
          }

          Button {
            text: "粘贴"
            bordered: true
            fontSize: Style.font.caption
            tooltipText: "从剪贴板粘贴（Ctrl+V）"
            onClicked: root.pasteClipboard()
          }

          Button {
            text: root.copied ? "已复制" : "复制"
            bordered: true
            fontSize: Style.font.caption
            enabled: root.resultText.length > 0
            tooltipText: "复制译文到剪贴板（Ctrl+Enter）"
            onClicked: root.copyResult()
          }

          Item { Layout.fillWidth: true }

          Text {
            Layout.maximumWidth: Style.space(300)
            text: root.statusText
            textFormat: Text.PlainText
            color: root.errorText.length > 0 ? Commons.Color.urgent : root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            horizontalAlignment: Text.AlignRight
            elide: Text.ElideRight
          }
        }

        BorderSurface {
          Layout.fillWidth: true
          Layout.fillHeight: true
          color: root.fieldFill
          borderSpec: Border.controlSpec("normal", root.foreground, root.accent)
          radius: Style.cornerRadius

          ScrollView {
            id: resultScroll
            anchors.fill: parent
            anchors.margins: Style.space(7)
            clip: true
            ScrollBar.vertical.policy: ScrollBar.AsNeeded

            TextArea {
              id: resultArea
              width: resultScroll.availableWidth
              readOnly: true
              selectByMouse: true
              persistentSelection: true
              wrapMode: TextArea.Wrap
              text: root.resultText
              placeholderText: "译文会显示在这里"
              placeholderTextColor: root.dim
              color: root.foreground
              selectionColor: Style.selectionFillFor(root.foreground, root.accent, Commons.Color.urgent)
              selectedTextColor: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              background: null
              leftPadding: 0
              rightPadding: 0
              topPadding: 0
              bottomPadding: 0
            }
          }
        }

        Text {
          Layout.fillWidth: true
          text: "Enter 翻译 · Shift+Enter 换行 · Ctrl+Enter 复制译文 · Esc 关闭"
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
        }
      }

      // ------------------------------------------------------ settings page
      ColumnLayout {
        anchors.fill: parent
        anchors.topMargin: card.contentTopInset
        anchors.rightMargin: card.contentRightInset
        anchors.bottomMargin: card.contentBottomInset
        anchors.leftMargin: card.contentLeftInset
        spacing: Style.spacing.sm
        visible: root.page === "settings"

        RowLayout {
          Layout.fillWidth: true
          Layout.preferredHeight: Style.space(34)
          spacing: Style.spacing.sm

          Text {
            text: "翻译设置"
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.heading
          }

          Item { Layout.fillWidth: true }

          Button {
            text: "保存"
            bordered: true
            fontSize: Style.font.caption
            onClicked: root.saveSettings()
          }

          Button {
            text: "返回"
            bordered: true
            fontSize: Style.font.caption
            onClicked: root.page = "translate"
          }
        }

        Text {
          Layout.fillWidth: true
          text: "兼容 OpenAI 的接口，会自动拼接 /chat/completions。密钥只保存在本机 " + root.configPath + "（权限 600）。留空密钥可用于本地服务；远程地址必须使用 https://，本地服务可以用 http://。"
          textFormat: Text.PlainText
          wrapMode: Text.WordWrap
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }

        RowLayout {
          Layout.fillWidth: true
          spacing: Style.spacing.md
          Text {
            Layout.preferredWidth: Style.space(88)
            text: "接口地址"
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
          }
          TextField {
            id: baseField
            Layout.fillWidth: true
            placeholderText: "https://api.openai.com/v1"
            font.family: root.fontFamily
            onTextChanged: root.draftBaseUrl = text
            onAccepted: root.saveSettings()
          }
        }

        RowLayout {
          Layout.fillWidth: true
          spacing: Style.spacing.md
          Text {
            Layout.preferredWidth: Style.space(88)
            text: "API 密钥"
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
          }
          TextField {
            id: keyField
            Layout.fillWidth: true
            password: true
            placeholderText: "sk-…（本地服务可留空）"
            font.family: root.fontFamily
            onTextChanged: root.draftApiKey = text
            onAccepted: root.saveSettings()
          }
        }

        RowLayout {
          Layout.fillWidth: true
          spacing: Style.spacing.md
          Text {
            Layout.preferredWidth: Style.space(88)
            text: "模型"
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
          }
          TextField {
            id: modelField
            Layout.fillWidth: true
            placeholderText: "gpt-4o-mini"
            font.family: root.fontFamily
            onTextChanged: root.draftModel = text
            onAccepted: root.saveSettings()
          }
        }

        RowLayout {
          Layout.fillWidth: true
          spacing: Style.spacing.md
          Text {
            Layout.preferredWidth: Style.space(88)
            text: "temperature"
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
          }
          TextField {
            id: tempField
            Layout.preferredWidth: Style.space(100)
            placeholderText: "留空 = 默认"
            font.family: root.fontFamily
            validator: DoubleValidator { bottom: 0; top: 2; decimals: 2 }
            onTextChanged: root.draftTemperature = text
            onAccepted: root.saveSettings()
          }
          Text {
            Layout.fillWidth: true
            text: "留空则用模型默认，推理模型建议留空"
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            elide: Text.ElideRight
          }
        }

        RowLayout {
          Layout.fillWidth: true
          spacing: Style.spacing.md
          Text {
            Layout.preferredWidth: Style.space(88)
            text: "额外要求"
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
          }
          TextField {
            id: promptField
            Layout.fillWidth: true
            placeholderText: "例如：保持技术术语不译；语气正式一些"
            font.family: root.fontFamily
            onTextChanged: root.draftPrompt = text
            onAccepted: root.saveSettings()
          }
        }

        Text {
          Layout.fillWidth: true
          visible: root.settingsError.length > 0
          text: root.settingsError
          textFormat: Text.PlainText
          wrapMode: Text.WordWrap
          color: Commons.Color.urgent
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }

        Item { Layout.fillHeight: true }

        Text {
          Layout.fillWidth: true
          text: "提示：把接口地址填成以 /chat/completions 结尾也可以。"
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }
      }
    }
  }
}
