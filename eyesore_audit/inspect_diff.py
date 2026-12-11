import json
import sys

a = json.load(open(sys.argv[1]))
b = json.load(open(sys.argv[2]))
kind = sys.argv[3]
index = int(sys.argv[4])
x = a[kind][index]
y = b[kind][index]
print("baseline", kind, index, x)
print("candidate", kind, index, y)
for key in sorted(set(x) | set(y)):
    if x.get(key) != y.get(key):
        print("DIFF", key, x.get(key), "=>", y.get(key))
