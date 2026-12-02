import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

Panel {
  id: root
  moduleName: "io.github.kevinl-jumbo.qldtides"
  ipcTarget: "io.github.kevinl-jumbo.qldtides"

  property var anchorItem: null
  property bool openedFromHotkey: false

  // The bar tracks the widget mounted in its slot — BarWidget.qml — not this
  // nested panel (same contract as the weather plugin).
  property var hostWidget: null
  readonly property var barIdentity: hostWidget || root

  // Every label. Text defaults to AutoText, which can load a URL from a
  // place name or a search string.
  component PlainText: Text {
    textFormat: Text.PlainText
  }

  function open() {
    openedFromHotkey = false
    setCenterHoverRevealSuppressed(false)
    root.controller.show()
    weatherLocationFile.reload()
    tidesLocationFile.reload()
    root.refresh()
  }

  function openFromHotkey() {
    openedFromHotkey = true
    root.controller.show()
    weatherLocationFile.reload()
    tidesLocationFile.reload()
    root.refresh()
    Qt.callLater(function() {
      if (root.opened) setCenterHoverRevealSuppressed(true)
    })
  }

  function close() {
    setCenterHoverRevealSuppressed(false)
    if (root.editingLocation) root.cancelEditingLocation()
    root.controller.hide()
  }

  function toggle() {
    if (root.opened) root.close()
    else root.openFromHotkey()
  }

  function switchPanel(direction) {
    if (root.bar && typeof root.bar.switchPanelFrom === "function")
      return root.bar.switchPanelFrom(root.barIdentity, direction)
    return false
  }

  function setCenterHoverRevealSuppressed(value) {
    var bar = root.bar
    if (!bar) return
    // The third-party bar facade exposes this name as the setter of a
    // read-only property, and calling it throws. Open and close must still
    // finish.
    try {
      if (typeof bar.setCenterHoverRevealSuppressed === "function")
        bar.setCenterHoverRevealSuppressed(value)
      else if ("centerHoverRevealSuppressed" in bar)
        bar.centerHoverRevealSuppressed = value
    } catch (e) {}
  }

  // Tide report built from the CKAN datastore (see Model.buildReport). Kept on
  // failure so stale data stays visible until the next successful fetch.
  property var tideReport: null
  property int fetchRetries: 0
  property bool fetchFailed: false

  // Ticks so "next tide", countdown, and current height track wall time.
  property var now: new Date()

  Timer {
    interval: 30 * 1000
    running: true
    repeat: true
    onTriggered: root.now = new Date()
  }

  // ---- Station selection. qldtides.json pins a station picked in the panel.
  //      Otherwise the panel follows the weather widget: weather.json when it
  //      names a place, and geo.omarchy.org when the widget is on auto-detect.
  readonly property string tidesLocationPath: Quickshell.env("HOME") + "/.local/state/omarchy/settings/qldtides.json"
  property var weatherLocationState: ({ name: "", latitude: null, longitude: null })
  // False until weather.json has been read, so a missing file is not confused
  // with a file that has not loaded yet.
  property bool weatherLocationKnown: false
  // Last place geo.omarchy.org returned. Kept when a later lookup fails.
  property var detectedWeatherState: ({ name: "", latitude: null, longitude: null })
  property bool detectingWeather: false
  readonly property bool weatherIsAuto: Model.isAutoLocation(weatherLocationState)
  readonly property var followedWeatherState: Model.effectiveLocation(weatherLocationState, detectedWeatherState)
  property var tidesSelection: ({ stationId: "", name: "", latitude: null, longitude: null })
  property var stations: []

  readonly property var pinnedStation: tidesSelection.stationId !== "" ? Model.findStation(stations, tidesSelection.stationId) : null
  // The file may also hold a place (weather.json's shape) instead of a station.
  readonly property bool hasOwnPlace: tidesSelection.latitude !== null && tidesSelection.longitude !== null
  readonly property var configuredLocationState: hasOwnPlace ? tidesSelection : followedWeatherState
  readonly property bool hasCoordinates: configuredLocationState.latitude !== null && configuredLocationState.longitude !== null

  onWeatherIsAutoChanged: {
    if (weatherIsAuto) detectWeatherLocation()
    else weatherDetectRetry.stop()
  }

  // Attempts so far in this cycle. A fresh detectWeatherLocation() starts
  // again at zero; the retry timer does not.
  property int weatherDetectRetries: 0
  // Set when this attempt's body contained a place, so a later empty exit
  // does not schedule another try.
  property bool weatherDetectGotPlace: false

  // The weather widget asks geo.omarchy.org whenever it has no saved place,
  // and again on its refresh. Same request, same timeout, same parser.
  // A failure retries after 2s, 5s, and 10s, then waits for the next refresh,
  // so a shell that starts before the network does still finds a place.
  function detectWeatherLocation() {
    weatherDetectRetries = 0
    weatherDetectRetry.stop()
    startWeatherDetect()
  }

  function startWeatherDetect() {
    if (!weatherLocationKnown || !weatherIsAuto || weatherDetectProc.running) return
    weatherDetectGotPlace = false
    detectingWeather = true
    weatherDetectProc.running = true
  }

  // scheduleIfEmpty is set from the process exit. The stream handler only
  // reports the body, so a place that arrives after an empty exit still
  // cancels the retry that exit scheduled.
  function finishWeatherDetect(raw, scheduleIfEmpty) {
    if (!weatherIsAuto) {
      detectingWeather = false
      weatherDetectRetry.stop()
      return
    }
    var detected = Model.parseLocationFile(raw)
    if (detected.latitude !== null && detected.longitude !== null) {
      weatherDetectGotPlace = true
      weatherDetectRetries = 0
      detectingWeather = false
      weatherDetectRetry.stop()
      var current = detectedWeatherState
      if (current && current.name === detected.name
          && current.latitude === detected.latitude
          && current.longitude === detected.longitude) return
      detectedWeatherState = detected
      return
    }
    if (!scheduleIfEmpty || weatherDetectGotPlace || weatherDetectRetry.running) return
    var delays = [2000, 5000, 10000]
    if (weatherDetectRetries >= delays.length) {
      detectingWeather = false
      return
    }
    weatherDetectRetry.interval = delays[weatherDetectRetries]
    weatherDetectRetries++
    weatherDetectRetry.restart()
  }

  Process {
    id: weatherDetectProc
    command: ["curl", "-fsS", "--max-time", "4", "https://geo.omarchy.org/"]
    stdout: StdioCollector {
      id: weatherDetectOut
      waitForEnd: true
      onStreamFinished: root.finishWeatherDetect(text, false)
    }
    onExited: root.finishWeatherDetect(weatherDetectOut.text, true)
  }

  Timer {
    id: weatherDetectRetry
    onTriggered: root.startWeatherDetect()
  }
  readonly property var stationMatch: hasCoordinates
    ? Model.nearestStation(stations, configuredLocationState.latitude, configuredLocationState.longitude)
    : null
  readonly property var station: pinnedStation
    || (stationMatch && stationMatch.km <= Model.MAX_STATION_KM ? stationMatch.station : null)
  readonly property string stationKey: station ? station.id : ""

  onStationKeyChanged: {
    tideReport = null
    fetchFailed = false
    fetchRetries = 0
    resolveProc.running = false
    fetchProc.running = false
    Qt.callLater(refresh)
  }

  property FileView stationsFile: FileView {
    path: decodeURIComponent(String(Qt.resolvedUrl("stations.json")).replace(/^file:\/\//, ""))
    printErrors: true
    onLoaded: root.stations = Model.parseStations(text())
  }

  property FileView weatherLocationFile: FileView {
    path: Quickshell.env("HOME") + "/.local/state/omarchy/settings/weather.json"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      root.weatherLocationState = Model.parseLocationFile(text())
      root.weatherLocationKnown = true
      if (root.weatherIsAuto) root.detectWeatherLocation()
    }
    onLoadFailed: {
      root.weatherLocationState = Model.parseLocationFile("")
      root.weatherLocationKnown = true
      root.detectWeatherLocation()
    }
  }

  property FileView tidesLocationFile: FileView {
    path: root.tidesLocationPath
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.tidesSelection = Model.parseTidesFile(text())
    onLoadFailed: root.tidesSelection = Model.parseTidesFile("")
  }

  Timer {
    interval: 1500
    running: true
    onTriggered: {
      weatherLocationFile.reload()
      tidesLocationFile.reload()
      if (root.stations.length === 0) stationsFile.reload()
    }
  }

  // ---- Station picker (click the station name). Typing filters the bundled
  //      station list locally; if no station name matches, the query is
  //      looked up as a town and the stations nearest to it are offered.
  readonly property int suggestionLimit: 6
  property bool editingLocation: false
  property bool savingLocation: false
  property var locationSuggestions: []
  property int suggestionIndex: 0
  property string pickerHint: ""
  property string geocodePendingQuery: ""
  property string geocodeActiveQuery: ""

  function startEditingLocation() {
    editingLocation = true
    savingLocation = false
    suggestionIndex = 0
    Qt.callLater(function() {
      locationField.text = ""
      root.updateSuggestions()
      locationField.forceActiveFocus()
    })
  }

  function cancelEditingLocation() {
    editingLocation = false
    savingLocation = false
    locationSuggestions = []
    pickerHint = ""
    geocodeDebounce.stop()
    Qt.callLater(function() { if (keyCatcher) keyCatcher.forceActiveFocus() })
  }

  function updateSuggestions() {
    if (!editingLocation || savingLocation) return
    var query = locationField.text.trim()
    var rows = Model.searchStations(stations, query, followedWeatherState, suggestionLimit)
    locationSuggestions = rows
    suggestionIndex = 0
    pickerHint = ""
    geocodeDebounce.stop()
    if (rows.length === 0 && Model.searchKey(query).length >= 3) {
      pickerHint = "Looking up “" + query + "”…"
      geocodeDebounce.restart()
    } else if (rows.length === 0 && query !== "") {
      pickerHint = "No matching station"
    }
  }

  function commitLocation() {
    var choices = locationSuggestions || []
    var index = Math.max(0, Math.min(suggestionIndex, choices.length - 1))
    if (choices[index]) pickSuggestion(choices[index])
  }

  function pickSuggestion(suggestion) {
    if (!suggestion) return
    if (suggestion.kind === "auto") {
      clearLocation()
      return
    }
    savingLocation = true
    locationSaveProc.command = ["bash", "-c",
      "mkdir -p \"$(dirname \"$1\")\" && printf '%s' \"$2\" > \"$1\"", "_",
      root.tidesLocationPath, Model.stationFileContents(suggestion.station)]
    locationSaveProc.running = true
  }

  // "Automatic" or ✕: forget the picked station and follow the weather
  // location again.
  function clearLocation() {
    locationSaveProc.command = ["rm", "-f", root.tidesLocationPath]
    locationSaveProc.running = true
    cancelEditingLocation()
  }

  Process {
    id: locationSaveProc
    onExited: function(exitCode) {
      tidesLocationFile.reload()
      if (root.savingLocation) root.cancelEditingLocation()
    }
  }

  // Town lookup for queries that match no station name. Only one curl runs at
  // a time; if the query moved on while a fetch was in flight, the latest
  // query is fetched right after.
  function requestGeocode() {
    geocodePendingQuery = locationField.text.trim()
    if (!geocodeProc.running) startGeocode()
  }

  function startGeocode() {
    geocodeActiveQuery = geocodePendingQuery
    geocodeProc.command = ["curl", "-fsS", "--max-time", "5", Model.geocodeUrl(geocodeActiveQuery)]
    geocodeProc.running = true
  }

  Process {
    id: geocodeProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (root.geocodePendingQuery !== root.geocodeActiveQuery) {
          Qt.callLater(root.startGeocode)
          return
        }
        // Ignore a late answer once the field matches stations by name again.
        if (!root.editingLocation || locationField.text.trim() !== root.geocodeActiveQuery
            || Model.searchStations(root.stations, root.geocodeActiveQuery, null, 1).length > 0) return
        var place = Model.bestPlace(text)
        var rows = place ? Model.stationsNear(root.stations, place, root.suggestionLimit) : []
        root.locationSuggestions = rows
        root.suggestionIndex = 0
        root.pickerHint = rows.length > 0 ? ""
          : place ? "No tide station within " + Model.MAX_STATION_KM + " km of " + place.name
          : "No matching station or town"
      }
    }
  }

  Timer {
    id: geocodeDebounce
    interval: 400
    onTriggered: root.requestGeocode()
  }

  // ---- Derived tide state.
  readonly property var events: Model.tideEvents(tideReport)
  readonly property var upcoming: Model.upcomingEvents(events, now, 4)
  readonly property var nextEvent: upcoming.length > 0 ? upcoming[0] : null
  readonly property var dayTides: Model.dayTides(events, now)
  readonly property var currentHeight: Model.heightAt(tideReport, now)

  // One line under the header for anything that explains missing data.
  readonly property string statusText: {
    if (stations.length === 0) return "Loading stations…"
    if (!station && detectingWeather && !hasCoordinates) return "Finding location…"
    if (!station && !hasCoordinates) return "Click PICK STATION to choose a tide station"
    if (!station) return "No Queensland tide station within " + Model.MAX_STATION_KM + " km of "
      + (configuredLocationState.name || "this location") + "; click to pick one"
    if (tideReport && tideReport.missingYears.length > 0)
      return "MSQ hasn't published " + tideReport.missingYears.join(", ") + " predictions for " + station.name + " yet"
    if (!nextEvent) return fetchFailed ? "Couldn't reach data.qld.gov.au" : "Fetching tides…"
    return ""
  }

  readonly property string waveIcon: "󰞍" // nf-md-waves
  // Kept visible with no place and no tide, so the panel can show why.
  readonly property string label: waveIcon

  // ---- Scrubbing: hovering/dragging over the curve moves the cursor along
  //      it. null = follow "now".
  property var scrubTime: null
  readonly property var cursorTime: scrubTime || now
  readonly property bool scrubbing: scrubTime !== null

  // ---- Fetching, in two curl runs (each with several URLs, responses split
  //      on Model.RESPONSE_SEPARATOR):
  //   1. resolve: package_show for the station's datasets → resource id per
  //      year. Done every refresh, so a newly published year is picked up
  //      without regenerating stations.json.
  //   2. fetch: datastore_search for the AEST days the panel needs.
  function curlCommand(urls) {
    return ["curl", "-fsS", "--max-time", "15", "-w", Model.RESPONSE_SEPARATOR].concat(urls)
  }

  function refresh() {
    if (!station) return
    fetchRetries = 0
    startResolve()
  }

  property var resolveUrls: []
  property var fetchRequests: []
  property var fetchMissingYears: []

  function startResolve() {
    if (resolveProc.running || fetchProc.running || !station) return
    var urls = [Model.packageShowUrl(station.highLowDataset)]
    if (station.intervalDataset) urls.push(Model.packageShowUrl(station.intervalDataset))
    resolveUrls = urls
    resolveProc.command = curlCommand(urls)
    resolveProc.running = true
  }

  function onResolved(text) {
    var parts = Model.splitResponses(text, resolveUrls.length)
    var highLowYears = parts ? Model.yearResources(parts[0]) : null
    var intervalYears = parts && parts.length > 1 ? Model.yearResources(parts[1]) : null
    if (!highLowYears) {
      scheduleRetry()
      return
    }
    var plan = Model.fetchPlan(highLowYears, intervalYears, new Date())
    if (plan.requests.length === 0) {
      // Nothing published for any needed day: report it rather than retry.
      tideReport = Model.buildReport([], [], plan.missingYears)
      fetchFailed = false
      return
    }
    fetchRequests = plan.requests
    fetchMissingYears = plan.missingYears
    fetchProc.command = curlCommand(plan.requests.map(function(r) { return r.url }))
    fetchProc.running = true
  }

  function onFetched(text) {
    var parts = Model.splitResponses(text, fetchRequests.length)
    var report = parts ? Model.buildReport(parts, fetchRequests, fetchMissingYears) : null
    if (!report) {
      scheduleRetry()
      return
    }
    tideReport = report
    fetchFailed = false
    fetchRetries = 0
  }

  function scheduleRetry() {
    if (fetchRetries >= 3) {
      fetchFailed = true
      return
    }
    fetchRetries++
    retryTimer.restart()
  }

  Timer {
    id: retryTimer
    interval: 2500
    onTriggered: root.startResolve()
  }

  Process {
    id: resolveProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.onResolved(text)
    }
  }

  Process {
    id: fetchProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.onFetched(text)
    }
  }

  // Predictions are stable; refetch occasionally so the needed days roll
  // forward past midnight.
  Timer {
    interval: 3 * 60 * 60 * 1000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: {
      if (root.weatherIsAuto) root.detectWeatherLocation()
      root.refresh()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: root.anchorItem
    owner: root.barIdentity
    bar: root.bar
    open: root.opened
    centerOnBar: true
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(480))
    contentHeight: panel.fittedContentHeight(tidesColumn.implicitHeight)

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      blocked: root.editingLocation
      onReturnRequested: root.startEditingLocation()
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }

      Column {
        id: tidesColumn
        width: parent.width
        spacing: Style.space(14)

        // ---- Header row: wave mark + location (click to edit) on the left;
        //      stats on the right.
        Item {
          width: parent.width
          height: Math.max(heroLeft.height, heroRight.height)

          Row {
            id: heroLeft
            anchors.left: parent.left
            anchors.leftMargin: Style.space(16)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(10)

            PlainText {
              anchors.verticalCenter: parent.verticalCenter
              text: root.waveIcon
              color: root.bar.foreground
              font.family: root.bar.fontFamily
              font.pixelSize: 30
            }

            Item {
              anchors.verticalCenter: parent.verticalCenter
              visible: !root.editingLocation
              width: locationLabel.implicitWidth
              height: locationLabel.implicitHeight

              PlainText {
                id: locationLabel
                // The station the tides are for; the configured place if no
                // station is in range.
                text: root.station
                  ? root.station.name.toUpperCase()
                  : root.configuredLocationState.name !== ""
                    ? root.configuredLocationState.name.toUpperCase()
                    : (root.hasCoordinates ? "" : "PICK STATION")
                color: locationHover.hovered ? root.bar.foreground : Qt.darker(root.bar.foreground, 1.4)
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.body
                font.letterSpacing: 1
              }

              TapHandler {
                onTapped: root.startEditingLocation()
              }
              HoverHandler {
                id: locationHover
                cursorShape: Qt.PointingHandCursor
              }
            }

            Row {
              visible: root.editingLocation
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(6)

              TextField {
                id: locationField
                width: Style.space(190)
                enabled: !root.savingLocation
                placeholderText: "Search stations or towns"
                foreground: root.bar.foreground
                font.family: root.bar.fontFamily

                onTextChanged: root.updateSuggestions()

                Keys.onPressed: function(event) {
                  if (event.key === Qt.Key_Escape) {
                    root.cancelEditingLocation()
                    event.accepted = true
                  } else if (event.key === Qt.Key_Down) {
                    if (root.suggestionIndex < root.locationSuggestions.length - 1) root.suggestionIndex++
                    event.accepted = true
                  } else if (event.key === Qt.Key_Up) {
                    if (root.suggestionIndex > 0) root.suggestionIndex--
                    event.accepted = true
                  } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                    root.commitLocation()
                    event.accepted = true
                  }
                }
              }

              // ✕ returns to following the weather location; becomes a
              // spinner while a picked location is being saved.
              Rectangle {
                width: Style.space(18)
                height: Style.space(18)
                anchors.verticalCenter: parent.verticalCenter
                radius: Math.min(4, Style.cornerRadius)
                color: !root.savingLocation && clearLocationArea.containsMouse ? Style.hoverFillFor(root.bar.foreground, Commons.Color.accent) : "transparent"

                PlainText {
                  anchors.centerIn: parent
                  text: root.savingLocation ? "󰦖" : "✕"
                  font.family: root.bar.fontFamily
                  color: Qt.darker(root.bar.foreground, 1.4)
                  font.pixelSize: Style.font.bodySmall

                  RotationAnimator on rotation {
                    running: root.savingLocation
                    from: 0; to: 360
                    duration: 800
                    loops: Animation.Infinite
                  }
                }

                MouseArea {
                  id: clearLocationArea
                  anchors.fill: parent
                  enabled: !root.savingLocation
                  hoverEnabled: true
                  cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                  onClicked: root.clearLocation()
                }
              }
            }
          }

          Column {
            id: heroRight
            width: tideStats.implicitWidth
            anchors.right: parent.right
            anchors.rightMargin: Style.space(20)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(12)

            Row {
              id: tideStats
              visible: !!root.nextEvent
              spacing: Style.space(36)

              Column {
                spacing: Style.space(5)
                PlainText {
                  text: "NOW"
                  color: Qt.darker(root.bar.foreground, 1.5)
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  font.letterSpacing: 1
                }
                PlainText {
                  text: Model.formatHeight(root.currentHeight)
                  color: root.bar.foreground
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.title
                }
              }

              Column {
                spacing: Style.space(5)
                PlainText {
                  text: "TIDE"
                  color: Qt.darker(root.bar.foreground, 1.5)
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  font.letterSpacing: 1
                }
                PlainText {
                  text: root.nextEvent ? (root.nextEvent.high ? "Rising" : "Falling") : ""
                  color: root.bar.foreground
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.title
                }
              }

              Column {
                spacing: Style.space(5)
                PlainText {
                  text: "RANGE"
                  color: Qt.darker(root.bar.foreground, 1.5)
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  font.letterSpacing: 1
                }
                PlainText {
                  text: Model.todayRange(root.events, root.now)
                  color: root.bar.foreground
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.title
                }
              }
            }
          }
        }

        // ---- Station suggestions while the picker is open.
        Column {
          visible: root.editingLocation && !root.savingLocation
            && (root.locationSuggestions.length > 0 || root.pickerHint !== "")
          width: parent.width
          spacing: 0

          PlainText {
            visible: root.pickerHint !== ""
            leftPadding: Style.space(16)
            topPadding: Style.space(6)
            bottomPadding: Style.space(6)
            text: root.pickerHint
            color: Qt.darker(root.bar.foreground, 1.5)
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.bodySmall
            font.italic: true
          }

          Repeater {
            model: root.locationSuggestions

            Rectangle {
              required property var modelData
              required property int index
              width: parent.width
              height: suggestionRow.implicitHeight + Style.space(12)
              radius: Style.cornerRadius
              color: index === root.suggestionIndex ? Style.hoverFillFor(root.bar.foreground, Commons.Color.accent) : "transparent"

              Row {
                id: suggestionRow
                anchors.left: parent.left
                anchors.leftMargin: Style.space(16)
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(8)

                PlainText {
                  text: modelData.name
                  color: index === root.suggestionIndex ? Style.hoverStateColor(root.bar.foreground, Commons.Color.accent) : root.bar.foreground
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.body
                }
                PlainText {
                  visible: text !== ""
                  text: modelData.description
                  color: Qt.darker(root.bar.foreground, 1.5)
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  anchors.verticalCenter: parent.verticalCenter
                }
              }

              MouseArea {
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onPositionChanged: root.suggestionIndex = index
                onClicked: root.pickSuggestion(modelData)
              }
            }
          }
        }

        PlainText {
          visible: text !== ""
          anchors.horizontalCenter: parent.horizontalCenter
          text: root.statusText
          color: Qt.darker(root.bar.foreground, 1.5)
          font.family: root.bar.fontFamily
          font.pixelSize: Style.font.bodySmall
          font.italic: true
        }

        // ---- Tide curve: rolling 24h window (6h back, 18h ahead) with
        //      6-hour grid, high/low markers, and a scrubbable cursor.
        Item {
          visible: !!root.tideReport && !!root.nextEvent
          width: parent.width
          height: Style.space(136)

          Canvas {
            id: tideCurve
            anchors.fill: parent
            anchors.leftMargin: Style.space(16)
            anchors.rightMargin: Style.space(20)

            readonly property color fg: root.bar.foreground
            onFgChanged: requestPaint()

            // Window geometry shared with the scrub handler.
            readonly property real windowStartMs: root.now.getTime() - 6 * 3600 * 1000
            readonly property real windowMs: 24 * 3600 * 1000

            function timeAtX(px) {
              var frac = Math.max(0, Math.min(1, px / width))
              var tm = windowStartMs + frac * windowMs

              // Gentle magnet: settle on a high/low when the pointer is
              // within ~15 minutes of it, so peaks are easy to land on
              // without the cursor fighting the hand elsewhere.
              var snapMs = 15 * 60 * 1000
              var best = null
              var targets = [root.now.getTime()]
              for (var i = 0; i < root.events.length; i++) targets.push(root.events[i].time.getTime())
              for (i = 0; i < targets.length; i++) {
                var d = Math.abs(targets[i] - tm)
                if (d <= snapMs && (best === null || d < Math.abs(best - tm))) best = targets[i]
              }
              return new Date(best !== null ? best : tm)
            }

            Connections {
              target: root
              function onTideReportChanged() { tideCurve.requestPaint() }
              function onNowChanged() { tideCurve.requestPaint() }
              function onScrubTimeChanged() { tideCurve.requestPaint() }
            }

            MouseArea {
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.SizeHorCursor
              onPositionChanged: function(mouse) { root.scrubTime = tideCurve.timeAtX(mouse.x) }
              onPressed: function(mouse) { root.scrubTime = tideCurve.timeAtX(mouse.x) }
              onExited: root.scrubTime = null
            }

            onPaint: {
              var ctx = getContext("2d")
              ctx.reset()
              if (!root.tideReport) return

              var w = width
              var h = height
              var captionPx = Style.font.caption
              var padTop = captionPx + 8
              // Two label bands below the plot: the cursor label in the
              // first, axis hour labels in the second.
              var padBottom = captionPx * 2 + 22
              var startMs = windowStartMs
              var endMs = startMs + windowMs

              // Sample the curve every 10 minutes.
              var pts = []
              var minH = Infinity
              var maxH = -Infinity
              for (var t = startMs; t <= endMs; t += 10 * 60 * 1000) {
                var v = Model.smoothHeightAt(root.tideReport, t)
                if (v === null) continue
                pts.push({ t: t, v: v })
                if (v < minH) minH = v
                if (v > maxH) maxH = v
              }
              if (pts.length < 2) return
              var span = Math.max(0.5, maxH - minH)
              minH -= span * 0.08
              maxH += span * 0.08

              function x(tm) { return (tm - startMs) / (endMs - startMs) * w }
              function y(v) { return padTop + (1 - (v - minH) / (maxH - minH)) * (h - padTop - padBottom) }

              var fgc = String(fg)
              ctx.font = captionPx + "px " + root.bar.fontFamily
              ctx.textAlign = "center"

              // Hour labels every 6 hours along the bottom (no grid lines).
              var tick = new Date(startMs)
              tick.setMinutes(0, 0, 0)
              while (tick.getHours() % 6 !== 0) tick.setTime(tick.getTime() + 3600 * 1000)
              ctx.globalAlpha = 0.45
              ctx.fillStyle = fgc
              for (var tm = tick.getTime(); tm < endMs; tm += 6 * 3600 * 1000) {
                ctx.fillText(Model.pad2(new Date(tm).getHours()), x(tm), h - 2)
              }

              // The curve itself.
              ctx.globalAlpha = 1
              ctx.strokeStyle = fgc
              ctx.lineWidth = 2
              ctx.lineJoin = "round"
              ctx.beginPath()
              ctx.moveTo(x(pts[0].t), y(pts[0].v))
              for (var i = 1; i < pts.length; i++) ctx.lineTo(x(pts[i].t), y(pts[i].v))
              ctx.stroke()

              // Cursor position (now, or wherever the pointer is scrubbing).
              var cursorMs = root.cursorTime.getTime()
              var cx = x(cursorMs)
              var cv = Model.smoothHeightAt(root.tideReport, cursorMs)

              // High/low markers (dots only — times live in the row below,
              // and the scrub cursor reads any point off the line).
              for (i = 0; i < root.events.length; i++) {
                var e = root.events[i]
                var em = e.time.getTime()
                if (em < startMs || em > endMs) continue
                var ex = x(em)
                var ey = y(e.height)
                ctx.globalAlpha = 1
                ctx.fillStyle = fgc
                ctx.beginPath()
                ctx.arc(ex, ey, 2.5, 0, Math.PI * 2)
                ctx.fill()
              }

              // "Now": a bolder line with its own dot on the curve. Always
              // drawn, so the present stays findable while scrubbing (dimmed
              // a little then, so the cursor leads).
              var nx = x(root.now.getTime())
              var nv = Model.smoothHeightAt(root.tideReport, root.now.getTime())
              ctx.globalAlpha = root.scrubbing ? 0.3 : 0.5
              ctx.strokeStyle = fgc
              ctx.lineWidth = 1.5
              ctx.beginPath()
              ctx.moveTo(nx, padTop)
              ctx.lineTo(nx, h - padBottom)
              ctx.stroke()
              if (nv !== null) {
                ctx.globalAlpha = root.scrubbing ? 0.6 : 1
                ctx.fillStyle = fgc
                ctx.beginPath()
                ctx.arc(nx, y(nv), 4, 0, Math.PI * 2)
                ctx.fill()
              }

              // Cursor: hairline, ringed dot riding the curve, and a
              // time · height label in the band under the plot. When not
              // scrubbing the cursor sits on "now" and just adds the ring.
              if (root.scrubbing) {
                ctx.globalAlpha = 0.45
                ctx.strokeStyle = fgc
                ctx.lineWidth = 1
                ctx.beginPath()
                ctx.moveTo(cx, padTop)
                ctx.lineTo(cx, h - padBottom)
                ctx.stroke()
              }
              if (cv !== null) {
                ctx.globalAlpha = 1
                ctx.fillStyle = fgc
                ctx.beginPath()
                ctx.arc(cx, y(cv), 4, 0, Math.PI * 2)
                ctx.fill()
                ctx.globalAlpha = 0.5
                ctx.strokeStyle = fgc
                ctx.lineWidth = 1
                ctx.beginPath()
                ctx.arc(cx, y(cv), 7.5, 0, Math.PI * 2)
                ctx.stroke()

                ctx.globalAlpha = 1
                ctx.fillStyle = fgc
                var labelText = Model.formatTime(root.cursorTime) + " · " + Model.formatHeight(cv)
                var labelX = Math.min(Math.max(cx, 40), w - 40)
                ctx.fillText(labelText, labelX, h - padBottom + captionPx + 10)
              }
            }
          }
        }

        // ---- Divider between the curve and the day's tides row.
        Rectangle {
          visible: root.dayTides.events.length > 0
          width: parent.width
          height: Style.spacing.hairline
          color: root.bar.foreground
          opacity: 0.12
        }

        // ---- The day's tides, chronological left to right, mirroring the
        //      weather forecast cells. Equal-width columns across the panel
        //      so a 4-tide day always fits inside the border.
        Item {
          visible: root.dayTides.events.length > 0
          width: parent.width
          height: eventsRow.height

          Row {
            id: eventsRow
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.leftMargin: Style.space(16)
            anchors.rightMargin: Style.space(20)
            spacing: 0

            readonly property int count: Math.max(1, root.dayTides.events.length)
            readonly property real cellWidth: width / count

            Repeater {
              model: root.dayTides.events

              Item {
                required property var modelData
                required property int index
                width: eventsRow.cellWidth
                height: cellRow.implicitHeight

                Row {
                  id: cellRow
                  // First cell hugs the left margin; the rest sit at the
                  // start of their column so the row reads as one grid.
                  anchors.left: parent.left
                  spacing: Style.space(8)

                  PlainText {
                    anchors.verticalCenter: parent.verticalCenter
                    text: modelData.high ? "▲" : "▼"
                    color: root.bar.foreground
                    font.family: root.bar.fontFamily
                    font.pixelSize: Style.font.title
                  }

                  Column {
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Style.space(2)

                    PlainText {
                      text: (modelData.high ? "HIGH" : "LOW") + (root.dayTides.label === "TOMORROW" ? " · TMRW" : "")
                      color: Qt.darker(root.bar.foreground, 1.4)
                      font.family: root.bar.fontFamily
                      font.pixelSize: Style.font.caption
                      font.letterSpacing: 1
                    }

                    Row {
                      spacing: Style.space(5)

                      PlainText {
                        text: Model.formatTime(modelData.time)
                        color: modelData.time.getTime() < root.now.getTime() ? Qt.darker(root.bar.foreground, 1.5) : root.bar.foreground
                        font.family: root.bar.fontFamily
                        font.pixelSize: Style.font.body
                      }
                      PlainText {
                        text: Model.formatHeight(modelData.height)
                        color: Qt.darker(root.bar.foreground, 1.5)
                        font.family: root.bar.fontFamily
                        font.pixelSize: Style.font.body
                      }
                    }
                  }
                }
              }
            }
          }
        }

        // ---- Attribution required by the data's CC BY 4.0 licence.
        PlainText {
          visible: !!root.tideReport
          anchors.right: parent.right
          anchors.rightMargin: Style.space(20)
          text: "Predictions: Maritime Safety Queensland · data.qld.gov.au"
          color: root.bar.foreground
          opacity: 0.4
          font.family: root.bar.fontFamily
          font.pixelSize: Style.font.caption
        }
      }
    }
  }
}
