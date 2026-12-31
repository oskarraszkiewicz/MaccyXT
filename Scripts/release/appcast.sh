#!/usr/bin/env bash
set -euo pipefail
[[ $# == 2 ]] || { echo 'Usage: appcast.sh APP ZIP' >&2; exit 2; }
app=$1
archive=$2
bin=${SPARKLE_BIN:-${SOURCE_PACKAGES_DIR:-build/UnicodeValidation/SourcePackages}/artifacts/sparkle/Sparkle/bin}
signature=$(cat "$archive.sig")
"$bin/sign_update" --account MaccyXT --verify "$archive" "$signature"
python3 - "$app" "$archive" "$signature" <<'PY'
import email.utils
import pathlib
import plistlib
import sys
import urllib.parse
import xml.etree.ElementTree as ET
import zipfile

app, archive = map(pathlib.Path, sys.argv[1:3])
with zipfile.ZipFile(archive) as package:
    info = plistlib.loads(package.read("MaccyXT.app/Contents/Info.plist"))
if info != plistlib.loads((app / "Contents/Info.plist").read_bytes()):
    sys.exit("Archive does not match app metadata")
version = info["CFBundleShortVersionString"]
base = "https://github.com/oskarraszkiewicz/MaccyXT/releases/download/"
url = base + urllib.parse.quote("v" + version, safe="") + "/" + urllib.parse.quote(archive.name)
rss = ET.Element("rss", {"version": "2.0", "xmlns:sparkle": "http://www.andymatuschak.org/xml-namespaces/sparkle"})
channel = ET.SubElement(rss, "channel")
ET.SubElement(channel, "title").text = "MaccyXT"
item = ET.SubElement(channel, "item")
ET.SubElement(item, "title").text = "MaccyXT " + version
ET.SubElement(item, "pubDate").text = email.utils.formatdate(usegmt=True)
ET.SubElement(item, "sparkle:version").text = info["CFBundleVersion"]
ET.SubElement(item, "sparkle:shortVersionString").text = version
ET.SubElement(item, "sparkle:minimumSystemVersion").text = info["LSMinimumSystemVersion"]
ET.SubElement(item, "enclosure", {"url": url, "length": str(archive.stat().st_size),
                                  "type": "application/zip", "sparkle:edSignature": sys.argv[3]})
ET.indent(rss)
ET.ElementTree(rss).write(archive.with_name("appcast.xml"), encoding="utf-8", xml_declaration=True)
PY
