"""WW-12: stream the OSM planet from the AWS open data bucket to stdout, with ranged retries (a plain curl was reset 2 times in 96 GB).

    python3 -I scripts/ww/stream_planet.py | osmium extract --bbox=W,S,E,N --strategy=simple -F pbf -f pbf -o out.osm.pbf -
"""
import sys, urllib.request, time
url="https://osm-pds.s3.amazonaws.com/planet-latest.osm.pbf"
size=96336880702; pos=0; out=sys.stdout.buffer; fails=0
while pos<size:
    try:
        req=urllib.request.Request(url,headers={"Range":f"bytes={pos}-"})
        with urllib.request.urlopen(req,timeout=60) as r:
            while True:
                b=r.read(1<<20)
                if not b: break
                out.write(b); pos+=len(b); fails=0
    except Exception as e:
        fails+=1; sys.stderr.write(f"retry at {pos}: {e}\n"); sys.stderr.flush()
        if fails>20: sys.exit(1)
        time.sleep(3)
sys.stderr.write("stream complete\n")
