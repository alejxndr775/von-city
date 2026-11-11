import json, collections
d=json.load(open('detroit_downtown.json'))
print('roads',len(d['roads']))
print('buildings',len(d['buildings']))
print(collections.Counter(r['lanes'] for r in d['roads']))
lens=[len(r['points']) for r in d['roads']]
print('pts per road min',min(lens),'max',max(lens),'avg',sum(lens)/len(lens))
widths=sorted(set(r['width'] for r in d['roads']))
print('widths',widths)
print('sample', d['roads'][0])
