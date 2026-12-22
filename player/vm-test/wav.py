import wave,sys,numpy as np
for f in sys.argv[1:]:
    w=wave.open(f);d=np.frombuffer(w.readframes(9**9),np.int16)
    if not len(d): print(f,'empty'); continue
    d=d.reshape(-1,w.getnchannels())[:,0].astype(float);r=w.getframerate();e=np.abs(d);n=r//200;b=[e[i:i+n].max() for i in range(0,len(e),n)];t=max(b)/3
    print(f,round(len(d)/r,2),'s, beeps at',[round(i/200,2) for i in range(1,len(b)) if b[i]>t and b[i-1]<=t],'peak',max(e))
