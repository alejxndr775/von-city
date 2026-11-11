import json, math, collections
d=json.load(open('detroit_downtown.json'))
roads=d['roads']
# find endpoint-touching pairs (shared endpoints) vs true crossings
def seg_int(p1,p2,p3,p4):
    d_=(p2[0]-p1[0])*(p4[1]-p3[1])-(p2[1]-p1[1])*(p4[0]-p3[0])
    if abs(d_)<1e-9: return None
    t=((p3[0]-p1[0])*(p4[1]-p3[1])-(p3[1]-p1[1])*(p4[0]-p3[0]))/d_
    u=((p3[0]-p1[0])*(p2[1]-p1[1])-(p3[1]-p1[1])*(p2[0]-p1[0]))/d_
    if 0<=t<=1 and 0<=u<=1:
        return (p1[0]+(p2[0]-p1[0])*t, p1[1]+(p2[1]-p1[1])*t, t, u)
    return None

# sample endpoints
ends=[]
for ri,r in enumerate(roads):
    pts=r['points']
    ends.append((pts[0],pts[-1]))
# count shared endpoints within 2px
from collections import defaultdict
grid=defaultdict(list)
for ri,(a,b) in enumerate(ends):
    for p in (a,b):
        key=(round(p[0]/5),round(p[1]/5))
        grid[key].append(ri)
print('roads',len(roads))
# check how many roads share endpoint with another
shared=0
for ri,(a,b) in enumerate(ends):
    found=False
    for p in (a,b):
        key=(round(p[0]/5),round(p[1]/5))
        for oj in grid[key]:
            if oj!=ri:
                # exact dist
                oa,ob=ends[oj]
                if math.hypot(p[0]-oa[0],p[1]-oa[1])<5 or math.hypot(p[0]-ob[0],p[1]-ob[1])<5:
                    found=True
    if found: shared+=1
print('roads sharing endpoint',shared)
# tags? check raw for bridge/layer/roundabout
raw=json.load(open('detroit_downtown_osm_raw.json'))
from collections import Counter
print('raw elements',len(raw['elements']))
br=Counter()
for el in raw['elements']:
    if el.get('type')!='way': continue
    tags=el.get('tags',{})
    if 'highway' in tags:
        if tags.get('bridge')=='yes': br['bridge']+=1
        if 'layer' in tags: br['layer_'+str(tags['layer'])]+=1
        if tags.get('junction')=='roundabout': br['roundabout']+=1
print('bridge/layer/roundabout in raw:',dict(br))
# check converted: any roundabout surviving? lanes?
print('converted lanes',Counter(r['lanes'] for r in roads))
# dual carriageway proximity: count road pairs whose centerlines within 800px for long overlap
# quick: bounding boxes overlapping heavily
