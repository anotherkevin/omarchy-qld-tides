// Tide data and math over Maritime Safety Queensland's tide predictions on
// the Queensland Government CKAN portal (data.qld.gov.au, CC-BY-4.0).
//
// Each station (see stations.json) has a high/low dataset and usually a
// 10-minute interval dataset, one datastore resource per calendar year.
// Times in the data are AEST (UTC+10, no daylight saving); heights are metres
// above the station datum (Lowest Astronomical Tide), so they are positive.

var CKAN = "https://www.data.qld.gov.au/api/3/action/"
var AEST_OFFSET_MS = 10 * 3600 * 1000
var DAY_MS = 24 * 3600 * 1000

// Beyond this the nearest station says little about the configured place
// (e.g. a weather location outside Queensland).
var MAX_STATION_KM = 150

// curl writes this after every transfer (-w), so one curl run with several
// URLs can be split back into one response per URL. A failed transfer still
// gets its separator, with an empty body.
var RESPONSE_SEPARATOR = "\u001e"

// weather.json holds {"name": ..., "latitude": ..., "longitude": ...} —
// same file and format the omarchy weather widget reads. A missing file, or
// one with no name and no coordinates, means the weather widget is on
// auto-detect (see isAutoLocation).
function parseLocationFile(raw) {
  var unset = { name: "", latitude: null, longitude: null }
  try {
    var data = JSON.parse(String(raw || ""))
    if (!data || typeof data !== "object") return unset

    var latitude = parseFloat(data.latitude)
    var longitude = parseFloat(data.longitude)
    var hasCoordinates = !isNaN(latitude) && !isNaN(longitude)
    return {
      name: typeof data.name === "string" ? data.name.replace(/^\s+|\s+$/g, "") : "",
      latitude: hasCoordinates ? latitude : null,
      longitude: hasCoordinates ? longitude : null
    }
  } catch (e) {
    return unset
  }
}

// Same rule as the weather widget: no name and no latitude means the place
// comes from geo.omarchy.org rather than from weather.json.
function isAutoLocation(state) {
  var s = state || {}
  return String(s.name || "") === "" && (s.latitude === null || s.latitude === undefined)
}

// The place the weather widget is showing. geo.omarchy.org answers in
// weather.json's shape, so both sides come from parseLocationFile. A failed
// lookup leaves `detected` empty and the caller keeps the last one.
function effectiveLocation(configured, detected) {
  return isAutoLocation(configured) && detected ? detected : configured
}

// ---- Stations

function parseStations(raw) {
  try {
    var data = JSON.parse(String(raw || ""))
    var list = data && data.stations
    if (!list || !list.length) return []
    return list.filter(function(s) {
      return s && s.id && s.name && s.highLowDataset
        && typeof s.latitude === "number" && typeof s.longitude === "number"
    })
  } catch (e) {
    return []
  }
}

function distanceKm(lat1, lon1, lat2, lon2) {
  var rad = Math.PI / 180
  var dLat = (lat2 - lat1) * rad
  var dLon = (lon2 - lon1) * rad
  var a = Math.sin(dLat / 2) * Math.sin(dLat / 2)
    + Math.cos(lat1 * rad) * Math.cos(lat2 * rad) * Math.sin(dLon / 2) * Math.sin(dLon / 2)
  return 6371 * 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a))
}

// {station, km} for the closest station, or null when there are none.
function nearestStation(stations, latitude, longitude) {
  var best = null
  for (var i = 0; i < stations.length; i++) {
    var km = distanceKm(latitude, longitude, stations[i].latitude, stations[i].longitude)
    if (best === null || km < best.km) best = { station: stations[i], km: km }
  }
  return best
}

function findStation(stations, id) {
  for (var i = 0; i < stations.length; i++) if (stations[i].id === id) return stations[i]
  return null
}

// qldtides.json: {"station": "<id>", "name": ...} for a picked station. A
// place ({"name", "latitude", "longitude"}, weather.json's shape) also works:
// the panel follows the nearest station to it.
function parseTidesFile(raw) {
  var place = parseLocationFile(raw)
  var stationId = ""
  try {
    var data = JSON.parse(String(raw || ""))
    if (data && typeof data.station === "string") stationId = data.station
  } catch (e) {}
  return { stationId: stationId, name: place.name, latitude: place.latitude, longitude: place.longitude }
}

function stationFileContents(station) {
  return JSON.stringify({ station: station.id, name: station.name }, null, 2) + "\n"
}

// ---- Station picker suggestions
//
// Rows: { kind: "station" | "auto", station, name, description }.

// Lower-case letters, digits and single spaces, so "kgari" finds "K'gari"
// and "erub" finds "Darnley Island (Erub)".
function searchKey(text) {
  return String(text || "").toLowerCase()
    .replace(/['’]/g, "")
    .replace(/[^a-z0-9]+/g, " ")
    .replace(/^\s+|\s+$/g, "")
}

function distanceText(km) {
  return km < 10 ? km.toFixed(1) + " km" : Math.round(km) + " km"
}

function hasOrigin(origin) {
  return !!origin && origin.latitude !== null && origin.longitude !== null
}

function stationRow(station, origin) {
  var description = ""
  if (hasOrigin(origin))
    description = distanceText(distanceKm(origin.latitude, origin.longitude, station.latitude, station.longitude))
      + (origin.name ? " from " + origin.name : "")
  return { kind: "station", station: station, name: station.name, description: description }
}

// Closest stations to a place (within MAX_STATION_KM), nearest first.
function stationsNear(stations, origin, limit) {
  if (!hasOrigin(origin)) return []
  var ranked = []
  for (var i = 0; i < stations.length; i++) {
    var km = distanceKm(origin.latitude, origin.longitude, stations[i].latitude, stations[i].longitude)
    if (km <= MAX_STATION_KM) ranked.push({ station: stations[i], km: km })
  }
  ranked.sort(function(a, b) { return a.km - b.km })
  return ranked.slice(0, limit).map(function(r) { return stationRow(r.station, origin) })
}

// Suggestions for the picker. Empty query: an "Automatic" row (follow the
// weather location) and the stations nearest to it. Otherwise stations whose
// name matches: whole-name prefix, then word prefix, then anywhere; ties go
// to the nearer station, or alphabetical without a weather location.
function searchStations(stations, query, origin, limit) {
  var q = searchKey(query)
  if (q === "") {
    var rows = []
    var nearest = hasOrigin(origin) ? nearestStation(stations, origin.latitude, origin.longitude) : null
    if (nearest && nearest.km <= MAX_STATION_KM)
      rows.push({ kind: "auto", station: nearest.station, name: "Automatic",
        description: "nearest to " + (origin.name || "weather location") + ": " + nearest.station.name })
    return rows.concat(stationsNear(stations, origin, limit - rows.length))
  }

  var matches = []
  for (var i = 0; i < stations.length; i++) {
    var key = searchKey(stations[i].name)
    var rank = key.indexOf(q) === 0 ? 0 : (" " + key).indexOf(" " + q) >= 0 ? 1 : key.indexOf(q) >= 0 ? 2 : -1
    if (rank < 0) continue
    var km = hasOrigin(origin) ? distanceKm(origin.latitude, origin.longitude, stations[i].latitude, stations[i].longitude) : 0
    matches.push({ station: stations[i], rank: rank, km: km })
  }
  matches.sort(function(a, b) {
    return a.rank - b.rank || a.km - b.km || (a.station.name < b.station.name ? -1 : 1)
  })
  return matches.slice(0, limit).map(function(m) { return stationRow(m.station, origin) })
}

// ---- CKAN requests

function packageShowUrl(datasetName) {
  return CKAN + "package_show?id=" + encodeURIComponent(datasetName)
}

function datastoreUrl(resourceId, ckanDates) {
  return CKAN + "datastore_search?resource_id=" + encodeURIComponent(resourceId)
    + "&fields=Date,Time,Ind,Reading&sort=_id&limit=1000"
    + "&filters=" + encodeURIComponent(JSON.stringify({ Date: ckanDates }))
}

// One response per URL, or null if the output doesn't hold exactly `count`.
function splitResponses(text, count) {
  var parts = String(text || "").split(RESPONSE_SEPARATOR)
  // The separator follows every response, leaving an empty tail.
  if (parts.length !== count + 1) return null
  return parts.slice(0, count)
}

// package_show response → {year: resourceId} for the yearly CSVs that are
// queryable. package_show is authoritative: the search index lists next
// year's resources before they are published.
function yearResources(raw) {
  try {
    var data = JSON.parse(String(raw || ""))
    if (!data.success) return null
    var out = {}
    var resources = data.result.resources || []
    for (var i = 0; i < resources.length; i++) {
      var r = resources[i]
      var m = /^(\d{4})\D/.exec(r.name || "")
      if (m && String(r.format).toUpperCase() === "CSV" && r.datastore_active) out[m[1]] = r.id
    }
    return out
  } catch (e) {
    return null
  }
}

function aestDay(ms) {
  var d = new Date(ms + AEST_OFFSET_MS)
  return { year: d.getUTCFullYear(), month: d.getUTCMonth() + 1, day: d.getUTCDate() }
}

function ckanDate(day) {
  return pad2(day.day) + "/" + pad2(day.month) + "/" + day.year
}

// AEST calendar days the panel draws from: yesterday (the curve looks six
// hours back) through the day after tomorrow (tomorrow's row, and the curve's
// eighteen hours ahead late in the evening).
function neededDays(now) {
  var out = []
  for (var k = -1; k <= 2; k++) out.push(aestDay(now.getTime() + k * DAY_MS))
  return out
}

// Datastore queries for the needed days, split by year so the plan works
// across New Year. Years with no published high/low resource are reported in
// missingYears; a missing interval resource only costs the 10-minute curve.
function fetchPlan(highLowYears, intervalYears, now) {
  var byYear = {}
  var years = []
  var days = neededDays(now)
  for (var i = 0; i < days.length; i++) {
    var y = String(days[i].year)
    if (!byYear[y]) { byYear[y] = []; years.push(y) }
    byYear[y].push(ckanDate(days[i]))
  }

  var requests = []
  var missingYears = []
  for (i = 0; i < years.length; i++) {
    y = years[i]
    if (highLowYears && highLowYears[y]) requests.push({ kind: "highlow", url: datastoreUrl(highLowYears[y], byYear[y]) })
    else missingYears.push(y)
    if (intervalYears && intervalYears[y]) requests.push({ kind: "interval", url: datastoreUrl(intervalYears[y], byYear[y]) })
  }
  return { requests: requests, missingYears: missingYears }
}

// "01/12/2026", "16:52" in AEST → epoch ms.
function parseAest(date, time) {
  var d = /^(\d{2})\/(\d{2})\/(\d{4})$/.exec(String(date || "").trim())
  var t = /^(\d{1,2}):(\d{2})$/.exec(String(time || "").trim())
  if (!d || !t) return NaN
  return Date.UTC(+d[3], +d[2] - 1, +d[1], +t[1], +t[2]) - AEST_OFFSET_MS
}

// Datastore responses (in fetchPlan order) → the report the panel draws:
// { events: [{time, high, height}], series: [{t, v}], missingYears }.
// null if any response is unusable, so the caller can retry.
function buildReport(parts, requests, missingYears) {
  var events = []
  var series = []
  for (var i = 0; i < requests.length; i++) {
    var data
    try {
      data = JSON.parse(String(parts[i] || ""))
    } catch (e) {
      return null
    }
    if (!data || !data.success || !data.result) return null

    var records = data.result.records || []
    for (var j = 0; j < records.length; j++) {
      var r = records[j]
      var ms = parseAest(r.Date, r.Time)
      var height = parseFloat(r.Reading)
      if (isNaN(ms) || isNaN(height)) continue
      var ind = String(r.Ind).trim()
      // Ind: 1 high water, -1 low water, 0 slack, 9 interval reading.
      if (requests[i].kind === "highlow" && (ind === "1" || ind === "-1"))
        events.push({ time: new Date(ms), high: ind === "1", height: height })
      else if (requests[i].kind === "interval" && ind === "9")
        series.push({ t: ms, v: height })
    }
  }
  events.sort(function(a, b) { return a.time.getTime() - b.time.getTime() })
  series.sort(function(a, b) { return a.t - b.t })
  return { events: events, series: series, missingYears: missingYears || [] }
}

// ---- Tide math over a report

function tideEvents(report) {
  return report && report.events ? report.events : []
}

function upcomingEvents(events, now, count) {
  var out = []
  for (var i = 0; i < events.length && out.length < count; i++) {
    if (events[i].time.getTime() > now.getTime()) out.push(events[i])
  }
  return out
}

// Sea level at an instant. From the 10-minute predictions where they cover
// it (linear between samples: the curve is drawn at the same spacing);
// otherwise a cosine between the surrounding high and low, the standard
// approximation for stations with only high/low predictions.
function smoothHeightAt(report, timeMs) {
  if (!report) return null
  var fromSeries = seriesHeightAt(report.series || [], timeMs)
  if (fromSeries !== null) return fromSeries
  return cosineHeightAt(report.events || [], timeMs)
}

function heightAt(report, now) {
  return smoothHeightAt(report, now.getTime())
}

function seriesHeightAt(series, timeMs) {
  var n = series.length
  if (n < 2 || timeMs < series[0].t || timeMs > series[n - 1].t) return null
  var lo = 0, hi = n - 1
  while (hi - lo > 1) {
    var mid = (lo + hi) >> 1
    if (series[mid].t <= timeMs) lo = mid
    else hi = mid
  }
  var a = series[lo], b = series[hi]
  // A gap (missing day) is not something to draw a straight line across.
  if (b.t - a.t > 20 * 60 * 1000) return null
  if (b.t === a.t) return a.v
  return a.v + (b.v - a.v) * (timeMs - a.t) / (b.t - a.t)
}

function cosineHeightAt(events, timeMs) {
  for (var i = 0; i < events.length - 1; i++) {
    var a = events[i], b = events[i + 1]
    var ta = a.time.getTime(), tb = b.time.getTime()
    if (timeMs < ta || timeMs > tb) continue
    if (a.high === b.high || tb === ta) return null
    var f = (timeMs - ta) / (tb - ta)
    return a.height + (b.height - a.height) * (1 - Math.cos(Math.PI * f)) / 2
  }
  return null
}

// ---- Formatting

// Heights are above Lowest Astronomical Tide, so normally positive; no "+".
function formatHeight(h) {
  if (h === null || h === undefined || isNaN(h)) return ""
  return h.toFixed(1) + "m"
}

function pad2(n) {
  return (n < 10 ? "0" : "") + n
}

function formatTime(date) {
  return pad2(date.getHours()) + ":" + pad2(date.getMinutes())
}

function dayLabel(date, now) {
  if (date.toDateString() === now.toDateString()) return "TODAY"
  return ["SUN", "MON", "TUE", "WED", "THU", "FRI", "SAT"][date.getDay()]
}

// Today's tidal swing: highest high minus lowest low of today's events.
function todayRange(events, now) {
  var highs = [], lows = []
  for (var i = 0; i < events.length; i++) {
    if (events[i].time.toDateString() !== now.toDateString()) continue
    if (events[i].high) highs.push(events[i].height)
    else lows.push(events[i].height)
  }
  if (highs.length === 0 || lows.length === 0) return ""
  return (Math.max.apply(null, highs) - Math.min.apply(null, lows)).toFixed(1) + "m"
}

function untilText(from, to) {
  var mins = Math.max(0, Math.round((to.getTime() - from.getTime()) / 60000))
  var h = Math.floor(mins / 60)
  var m = mins % 60
  if (h === 0) return m + " min"
  return h + "h " + pad2(m) + "m"
}

// Open-Meteo geocoding URL for a town the station picker didn't match by name.
function geocodeUrl(query) {
  return "https://geocoding-api.open-meteo.com/v1/search?name=" + encodeURIComponent(query)
    + "&count=5&language=en&format=json&countryCode=AU"
}

// The place to search near: the first Queensland result, else the first.
function bestPlace(raw) {
  var places = parseGeocodingResults(raw)
  for (var i = 0; i < places.length; i++) if (/Queensland/.test(places[i].description)) return places[i]
  return places.length > 0 ? places[0] : null
}

// Open-Meteo geocoding response → [{name, description, latitude, longitude}].
function parseGeocodingResults(raw) {
  try {
    var data = JSON.parse(String(raw || "{}"))
    var results = data.results
    if (!results || !results.length) return []

    var out = []
    for (var i = 0; i < results.length; i++) {
      var r = results[i]
      if (!r || !r.name || r.latitude === undefined || r.longitude === undefined) continue
      var region = [r.admin1, r.country].filter(function(part) { return !!part }).join(", ")
      out.push({
        name: String(r.name),
        description: region,
        latitude: r.latitude,
        longitude: r.longitude
      })
    }
    return out
  } catch (e) {
    return []
  }
}

// Tides for the day the panel is showing, chronological. That is today's
// events; once today's last event has passed, tomorrow's — the row stays
// forward-looking in the evening.
function dayTides(events, now) {
  var today = [], tomorrow = []
  var tomorrowDate = new Date(now.getTime() + 24 * 3600 * 1000)
  for (var i = 0; i < events.length; i++) {
    var d = events[i].time.toDateString()
    if (d === now.toDateString()) today.push(events[i])
    else if (d === tomorrowDate.toDateString()) tomorrow.push(events[i])
  }
  var todayRemaining = today.filter(function(e) { return e.time.getTime() > now.getTime() })
  if (todayRemaining.length === 0 && tomorrow.length > 0) return { label: "TOMORROW", events: tomorrow }
  return { label: "TODAY", events: today }
}
