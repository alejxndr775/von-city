import json, collections
d=json.load(open('detroit_downtown.json'))
print(collections.Counter(r.get('layer',0) for r in d['roads']))
print('bridges', sum(1 for r in d['roads'] if r.get('bridge')))
print('version check keys', sorted(d['roads'][0].keys()))
