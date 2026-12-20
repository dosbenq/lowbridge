import sys,json
sys.path.insert(0,'scripts/pl3')
import make_sketches as M
FAY=(35.0527,-78.8784);GVL=(35.6127,-77.3664);HIC=(35.7332,-81.3412);RMT=(35.9382,-77.7905);BUR=(36.0957,-79.4378);LUM=(34.6182,-79.0089)
S=[("h1-fay-ral",[("pt",FAY),("pt",M.RAL)]),
("h2-gvl-rmt-ral-spur",[("pt",GVL),("pt",RMT),("pt",M.RAL),("spur",0,2500)]),
("h3-hic-clt-sal-loop",[("pt",HIC),("pt",M.CLT),("loop",1200),("pt",M.SAL)]),
("h4-bur-gso-wsm",[("pt",BUR),("pt",M.GSO),("pt",M.WSM)]),
("h5-lum-fay-gol",[("pt",LUM),("pt",FAY),("pt",M.GOL)]),
("h6-avl-hic",[("pt",M.AVL),("pt",M.MAR),("pt",HIC)]),
("h7-ilm-lum",[("pt",M.ILM),("pt",LUM)]),
("h8-dur-rmt-gvl",[("pt",M.DUR),("pt",RMT),("pt",GVL),("spur",180,3000)])]
import os
os.makedirs('held/sk',exist_ok=True)
for i,(n,o) in enumerate(S,start=101):
    d=M.make(i,n,o); json.dump(d,open(f'held/sk/{n}.json','w'))
    print(n,len(d['points']))
