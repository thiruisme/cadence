# Test music: tones and noise made by ffmpeg, tagged, in every format that matters.
import subprocess, os, sys, concurrent.futures as cf
root = sys.argv[1]
A = [ # artist, album, year, format, [discs of titles], colour, seconds, genre
 ("Kira Vale","Glass Harbour",2019,"flac",[["Salt Line","Low Tide","Lanterns","Glass Harbour","Undertow"],["Second Shore","Buoy","Home Lights"]],"0x1f6f8b",95,"Electronic"),
 ("இளங்கோ","மழைக்காலம்",2021,"m4a",[["முதல் மழை","சாலை ஓரம்","நீல வானம்","கடல் காற்று"]],"0xc0392b",80,"Tamil"),
 ("月野ミオ","夜の電車",2018,"mp3",[["始発","夜の電車","雨の窓","終点"]],"0xe67e22",85,"J-Pop"),
 ("Kira Vale","Paper Sun",2023,"alac",[["Paper Sun","Fold","Crease"]],"0xf1c40f",70,"Electronic"),
 ("Dorn","Room Tone",2015,"wav",[["Room One","Room Two"]],"0x7f8c8d",40,"Ambient"),
 ("Dorn","Ogg Pieces",2016,"ogg",[["Vorbis One","Vorbis Two"]],"0x27ae60",60,"Ambient"),
 ("Dorn","Opus Pieces",2017,"opus",[["Opus One","Opus Two"]],"0x8e44ad",60,"Ambient"),
 ("Hollis Reed","Hi Res",2024,"flac96",[["Ninety Six","Twenty Four Bit"]],"0x2c3e50",60,"Jazz"),
 ("Hollis Reed","Segue",2022,"gapless",[["Segue I","Segue II","Segue III"]],"0xd35400",20,"Jazz"),
 ("Various Artists","Night Drive",2020,"comp",[["Arclight","Exit Nine","Median","Overpass"]],"0xff2d95",50,"Soundtrack"),
]
jobs=[]
def run(*a): subprocess.run(["ffmpeg","-hide_banner","-loglevel","error","-y",*a],check=True)
n=0
for ai,(artist,album,year,fmt,discs,colour,sec,genre) in enumerate(A):
    d=f"{root}/{artist}/{album}"; os.makedirs(d,exist_ok=True)
    cover=f"{d}/cover.jpg"
    if not os.path.exists(cover): run("-f","lavfi","-i",f"color={colour}:s=900x900","-vf",f"drawbox=x={100+ai*40}:y=150:w=300:h=600:color=white@0.9:t=fill,drawbox=x=0:y={80*ai}:w=900:h=40:color=black:t=fill","-frames:v","1",cover)
    t0=0
    for di,titles in enumerate(discs):
        for ti,title in enumerate(titles):
            n+=1
            dur=sec+ (0 if fmt=="gapless" else 7*ti)
            f0=110*2**(((n*5)%24)/12)
            who = ["Kira Vale","月野ミオ","இளங்கோ","Dorn"][ti%4] if fmt=="comp" else artist
            ext={"alac":"m4a","flac96":"flac","gapless":"flac","comp":"mp3"}.get(fmt,fmt)
            codec={"flac":["-c:a","flac"],"m4a":["-c:a","aac","-b:a","256k"],"mp3":["-c:a","libmp3lame","-q:a","2"],"alac":["-c:a","alac"],"wav":["-c:a","pcm_s16le"],
              "ogg":["-c:a","vorbis","-strict","-2","-b:a","160k"],"opus":["-c:a","libopus","-b:a","128k"],"flac96":["-c:a","flac","-ar","96000","-sample_fmt","s32"],"gapless":["-c:a","flac"],"comp":["-c:a","libmp3lame","-b:a","320k"]}[fmt]
            sr = 96000 if fmt=="flac96" else 48000 if fmt=="opus" else 44100
            if fmt=="gapless":   # one steady tone cut in three: any gap is heard as a click or silence
                src=f"aevalsrc=0.2*sin(2*PI*220*(t+{t0}))|0.2*sin(2*PI*330*(t+{t0})):s={sr}:d={dur}"; t0+=dur
            else:
                src=(f"aevalsrc='0.25*sin(2*PI*{f0}*t)*(0.55+0.45*sin(2*PI*0.09*t))+0.2*sin(2*PI*{f0*1.5}*t)*pow(max(0\\,sin(2*PI*1*t))\\,8)+0.3*random(0)*pow(max(0\\,1-mod(t\\,0.5)*9)\\,3)"
                     f"|0.25*sin(2*PI*{f0*1.003}*t)*(0.55+0.45*sin(2*PI*0.07*t))+0.2*sin(2*PI*{f0*2}*t)*pow(max(0\\,sin(2*PI*1*t))\\,8)+0.3*random(1)*pow(max(0\\,1-mod(t\\,0.5)*9)\\,3)':s={sr}:d={dur}")
            name=(f"{di+1}-" if len(discs)>1 else "")+f"{ti+1:02d} {title}.{ext}"
            meta=["-metadata",f"title={title}","-metadata",f"artist={who}","-metadata",f"album_artist={artist}","-metadata",f"album={album}","-metadata",f"track={ti+1}/{len(titles)}","-metadata",f"disc={di+1}/{len(discs)}","-metadata",f"date={year}","-metadata",f"genre={genre}"]
            out=f"{d}/{name}"
            if not os.path.exists(out): jobs.append(("-f","lavfi","-i",src,*codec,*meta,out))
            if album in("Glass Harbour","夜の電車") and ti<2:
                with open(out.rsplit(".",1)[0]+".lrc","w") as l:
                    for k in range(12): l.write(f"[00:{k*6:02d}.00]{title} {k+1}\n" if k*6<60 else f"[01:{k*6-60:02d}.00]{title} {k+1}\n")
with cf.ThreadPoolExecutor(6) as p: list(p.map(lambda a: run(*a),jobs))
print(n,"songs")
