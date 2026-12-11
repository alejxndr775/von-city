import glob
import hashlib
import os
import sys

for path in sorted(glob.glob(os.path.join(sys.argv[1], "*.png"))):
    with open(path, "rb") as f:
        digest = hashlib.sha256(f.read()).hexdigest()[:16]
    print(os.path.basename(path), os.path.getsize(path), digest)
