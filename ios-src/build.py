import os,base64,json,hashlib,sys
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
H=os.path.dirname(os.path.abspath(__file__));src=sys.argv[1];out=sys.argv[2]
s=open(src).read()
def rep(a,b,n=1):
    global s
    assert s.count(a)>=1,a[:60]; s=s.replace(a,b) if n==0 else s.replace(a,b,n)
rep('/userimg/','userimg/',0)
rep('if(window.AndroidApp){try{const up=','if(window.AndroidApp&&!AndroidApp.web){try{const up=')
head='<meta name="apple-mobile-web-app-capable" content="yes"><meta name="mobile-web-app-capable" content="yes"><meta name="apple-mobile-web-app-title" content="Anestesia"><link rel="apple-touch-icon" href="icon-180.png"><link rel="manifest" href="manifest.json"><meta name="robots" content="noindex,nofollow"><script>'+open(H+'/shim.js').read()+'</script>'
rep('<head><meta charset="utf-8">','<head><meta charset="utf-8">'+head)
rep('<title>Calcolatore anestesia</title>','<title>Anestesia</title>')
pw=open(H+'/.pw').read().strip();salt=bytes.fromhex(open(H+'/.salt').read().strip())
key=hashlib.pbkdf2_hmac('sha256',pw.encode(),salt,600000,32);iv=os.urandom(12)
ct=AESGCM(key).encrypt(iv,s.encode(),None)
b=lambda x:base64.b64encode(x).decode()
sh=open(H+'/shell.html').read().replace('__SALT__',b(salt)).replace('__IV__',b(iv)).replace('__CT__',b(ct))
os.makedirs(out,exist_ok=True);open(out+'/index.html','w').write(sh)
open(out+'/sw.js','w').write(open(H+'/sw.js').read().replace('anest-ios-v1','anest-ios-'+b(iv)[:8].replace('/','_').replace('+','-')))
json.dump({"name":"Anestesia","short_name":"Anestesia","start_url":"./","scope":"./","display":"standalone","background_color":"#f4f6f7","theme_color":"#0f6e74","icons":[{"src":"icon-180.png","sizes":"180x180","type":"image/png"},{"src":"icon-512.png","sizes":"512x512","type":"image/png"}]},open(out+'/manifest.json','w'),ensure_ascii=False)
print('built',len(sh))
