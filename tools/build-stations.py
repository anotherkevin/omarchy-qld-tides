#!/usr/bin/env python3
"""Build stations.json: the Queensland tide stations the plugin can show.

Run from the repo root and commit the result:

    python3 tools/build-stations.py

Re-run it at least once a year, after MSQ publishes the new year's
predictions (usually around New Year), and whenever stations are added or
renamed. The "years" fields and the "generated" date in stations.json are a
snapshot from the last run; the plugin resolves the current year's resources
at runtime and must not rely on them being up to date.

Sources are Maritime Safety Queensland's tide prediction datasets on the
Queensland Government CKAN portal (data.qld.gov.au, CC-BY-4.0). Each station
has a "predicted high/low data" dataset and usually a "predicted interval
data" (10-minute) dataset, with one CSV resource per year.

Only stable facts go in the output: dataset names, station number, name and
coordinates. Resource IDs change every year, so the plugin resolves them at
runtime from the dataset name. Coordinates are not in the CKAN metadata or
the datastore, only in each CSV's header block, so we stream just the header
of one file per station.

Standard library only.
"""

import datetime
import json
import re
import sys
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

CKAN = "https://www.data.qld.gov.au/api/3/action/"
HILO_TAG = "predicted high low data"
HILO_SUFFIX = "-predicted-high-low-data"
INTERVAL_SUFFIX = "-predicted-interval-data"
USER_AGENT = "omarchy-qld-tides-station-builder"
OUTPUT = Path(__file__).resolve().parent.parent / "stations.json"


def http_get(url):
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    return urllib.request.urlopen(req, timeout=60)


def ckan(action, **params):
    url = CKAN + action + "?" + urllib.parse.urlencode(params)
    with http_get(url) as resp:
        body = json.load(resp)
    if not body.get("success"):
        raise RuntimeError(f"CKAN {action} failed: {body.get('error')}")
    return body["result"]


def search_tag(tag):
    result = ckan("package_search", fq=f'tags:"{tag}"', rows=1000)
    if result["count"] > len(result["results"]):
        raise RuntimeError(f"tag {tag!r}: {result['count']} datasets, paging not implemented")
    return result["results"]


def year_resources(dataset):
    """{year: resource} for resources named like '2026—…' and in CSV format."""
    out = {}
    for res in dataset["resources"]:
        m = re.match(r"(\d{4})\D", res.get("name", ""))
        if m and res.get("format", "").upper() == "CSV":
            out[int(m.group(1))] = res
    return out


def read_header(url):
    """Header block of an MSQ tide CSV as {key: value}, stopping at the data rows."""
    header = {}
    with http_get(url) as resp:
        for raw in resp:
            line = raw.decode("latin-1").strip()
            if line.startswith("Date"):
                break
            if "=" in line:
                key, _, value = line.partition("=")
                header[key.strip()] = value.strip().lstrip(",").strip()
    return header


def degrees_minutes(text):
    """'-21 17' → -21.2833. The sign lives on the degrees, which can be '-0'."""
    parts = text.split()
    if len(parts) != 2:
        raise ValueError(f"unexpected coordinate {text!r}")
    deg, mins = parts
    value = abs(int(deg)) + int(mins) / 60
    return round(-value if deg.startswith("-") else value, 4)


def station_from(hilo, interval):
    hilo_years = year_resources(hilo)
    if not hilo_years:
        raise ValueError("no yearly CSV resources")
    latest = hilo_years[max(hilo_years)]
    header = read_header(latest["url"])

    zone = header.get("Time Zone")
    if zone != "1000E":
        raise ValueError(f"unexpected time zone {zone!r}")

    interval_years = sorted(year_resources(interval)) if interval else []
    return {
        "id": header["Tidal Station Number"],
        # Dataset titles read better than the header's upper-case names:
        # "Half Tide Tug Harbour tide gauge—predicted high/low data".
        "name": re.split(r"\s*tide gauge|—", hilo["title"])[0].strip(),
        "latitude": degrees_minutes(header["Latitude  Degrees Minutes"]),
        "longitude": degrees_minutes(header["Longitude Degrees Minutes"]),
        "datum": header.get("Station Datum", ""),
        "highLowDataset": hilo["name"],
        "intervalDataset": interval["name"] if interval else None,
        "highLowYears": sorted(hilo_years),
        "intervalYears": interval_years,
    }


def main():
    # package_search is only used to discover dataset names. Its index lists
    # resources that are not published yet (in Dec 2026 it showed 2027 CSVs
    # that 404 and that resource_show denies), so the resource lists come
    # from package_show, which is authoritative.
    hilo_names = [d["name"] for d in search_tag(HILO_TAG) if d["name"].endswith(HILO_SUFFIX)]
    interval_names = {d["name"] for d in search_tag("predicted interval data")}

    stations, problems = [], []

    def build(hilo_name):
        try:
            twin = hilo_name[: -len(HILO_SUFFIX)] + INTERVAL_SUFFIX
            hilo = ckan("package_show", id=hilo_name)
            interval = ckan("package_show", id=twin) if twin in interval_names else None
            return station_from(hilo, interval), None
        except Exception as e:  # report every bad station, not just the first
            return None, f"{hilo_name}: {e}"

    with ThreadPoolExecutor(max_workers=8) as pool:
        for station, problem in pool.map(build, hilo_names):
            if station:
                stations.append(station)
            else:
                problems.append(problem)

    stations.sort(key=lambda s: s["name"].lower())
    OUTPUT.write_text(json.dumps({
        "generated": datetime.date.today().isoformat(),
        "regenerate": "python3 tools/build-stations.py (yearly, after new predictions are published)",
        "source": "Maritime Safety Queensland tide predictions, data.qld.gov.au (CC-BY-4.0)",
        "timeZone": "UTC+10:00 (AEST, no daylight saving)",
        "stations": stations,
    }, indent=2, ensure_ascii=False) + "\n")

    no_interval = [s["name"] for s in stations if not s["intervalDataset"]]
    print(f"Wrote {len(stations)} stations to {OUTPUT.name}")
    if no_interval:
        print(f"  without interval data: {', '.join(no_interval)}")
    for p in problems:
        print(f"  skipped {p}", file=sys.stderr)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
