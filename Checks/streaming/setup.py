import json,urllib.request,urllib.parse,time,secrets,os
def call(url,body=None,h={},m=None):
    d=None if body is None else json.dumps(body).encode()
    r=urllib.request.Request(url,data=d,headers={"Content-Type":"application/json",**h},method=m or ("GET" if d is None else "POST"))
    try:
        with urllib.request.urlopen(r,timeout=30) as x: t=x.read(); return x.status,(json.loads(t) if t[:1] in b"{[" and t else t)
    except urllib.error.HTTPError as e: return e.code,e.read()[:300]
if os.path.exists("test.json"): T=json.load(open("test.json"))
else:
    T={"user":"tester","password":"test-"+secrets.token_hex(4)}; json.dump(T,open("test.json","w"))
N="http://127.0.0.1:14533"; J="http://127.0.0.1:18096"
print("nd",call(N+"/auth/createAdmin",{"username":T["user"],"password":T["password"]})[0])
for _ in range(60):
    try:
        s,b=call(J+"/System/Info/Public")
        if s==200 and isinstance(b,dict): break
    except Exception as e: pass
    time.sleep(1)
print("jf",s,b)
A={"Authorization":'MediaBrowser Client="Setup", Device="mac", DeviceId="setup", Version="1"'}
print(call(J+"/Startup/Configuration",{"UICulture":"en-US","MetadataCountryCode":"US","PreferredMetadataLanguage":"en"},A)[0])
print(call(J+"/Startup/User",None,A))
print(call(J+"/Startup/User",{"Name":T["user"],"Password":T["password"]},A)[0])
q=urllib.parse.urlencode({"name":"Music","collectionType":"music","paths":"/music","refreshLibrary":"true"})
print(call(J+"/Library/VirtualFolders?"+q,{"LibraryOptions":{"EnableInternetProviders":False,"TypeOptions":[]}},A))
print(call(J+"/Startup/Complete",{},A)[0])
s,b=call(J+"/Users/AuthenticateByName",{"Username":T["user"],"Pw":T["password"]},A); print(s, list(b) if isinstance(b,dict) else b)
