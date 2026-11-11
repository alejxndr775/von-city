import json, math
d=json.load(open('detroit_downtown.json'))
roads=d['roads']
def sample_sharp(pts, step=120.0):
    out=[]
    for i in range(len(pts)-1):
        a=pts[i]; b=pts[i+1]
        dist=math.hypot(b[0]-a[0],b[1]-a[1])
        divs=max(2,int(math.ceil(dist/max(step,1.0))))
        for j in range(divs+1):
            if j==0 and i>0: continue
            t=j/divs
            out.append([a[0]+(b[0]-a[0])*t, a[1]+(b[1]-a[1])*t])
    return out
polys=[sample_sharp(r['points']) for r in roads]
layers=[r.get('layer',0) for r in roads]
# find intersections between layer1 and layer0 segments (bbox broadphase per road)
def seg_int(p1,p2,p3,p4):
    dd=(p2[0]-p1[0])*(p4[1]-p3[1])-(p2[1]-p1[1])*(p4[0]-p3[0])
    if abs(dd)<1e-9: return None
    t=((p3[0]-p1[0])*(p4[1]-p3[1])-(p3[1]-p1[1])*(p4[0]-p3[0]))/dd
    u=((p3[0]-p1[0])*(p2[1]-p1[1])-(p3[1]-p1[1])*(p2[0]-p1[0]))/dd
    if 0<=t<=1 and 0<=u<=1: return True
    return None
# road bboxes
boxes=[]
for pts in polys:
    xs=[p[0] for p in pts]; ys=[p[1] for p in pts]
    boxes.append((min(xs),min(ys),max(xs),max(ys)))
n1=sum(1 for l in layers if l!=0)
print('nonzero layer roads:',n1)
cross=0
for i in range(len(roads)):
    if layers[i]==0: continue
    for j in range(len(roads)):
        if layers[j]!=0: continue
        if boxes[i][0]>boxes[j][2] or boxes[j][0]>boxes[i][2] or boxes[i][1]>boxes[j][3] or boxes[j][1]>boxes[i][3]:
            continue
        hit=False
        for a in range(len(polys[i])-1):
            for b in range(len(polys[j])-1):
                if seg_int(polys[i][a],polys[i][a+1],polys[j][b],polys[j][b+1]):
                    hit=True; break
            if hit: break
        if hit: cross+=1
print('grade roads crossed by elevated roads:',cross)
