import sys
sys.argv = ["osm_import.py", "--from-cache", "detroit_downtown_osm_raw.json", "--out", "detroit_downtown.json"]
exec(open("osm_import.py").read())
