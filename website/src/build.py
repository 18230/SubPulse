import json, html, re, sys
import os; sys.path.insert(0,os.path.dirname(os.path.abspath(__file__)))
from i18n import DICT, EN
GH="https://github.com/18230/SubPulse"; REL=GH+"/releases/latest"
DL_MAC="/download/mac"
DL_APK="/download/android"
I={
"GH":'<svg viewBox="0 0 24 24" fill="currentColor"><path d="M12 .5a11.5 11.5 0 00-3.64 22.41c.58.1.79-.25.79-.56v-2c-3.2.7-3.88-1.37-3.88-1.37-.53-1.33-1.28-1.69-1.28-1.69-1.05-.72.08-.7.08-.7 1.16.08 1.77 1.19 1.77 1.19 1.03 1.77 2.7 1.26 3.36.96.1-.75.4-1.26.73-1.55-2.55-.29-5.24-1.28-5.24-5.68 0-1.25.45-2.28 1.19-3.08-.12-.29-.52-1.46.11-3.04 0 0 .97-.31 3.17 1.18a11 11 0 015.77 0c2.2-1.49 3.17-1.18 3.17-1.18.63 1.58.23 2.75.11 3.04.74.8 1.19 1.83 1.19 3.08 0 4.41-2.69 5.38-5.25 5.67.41.36.78 1.06.78 2.14v3.17c0 .31.21.67.8.56A11.5 11.5 0 0012 .5z"/></svg>',
"GLOBE":'<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8"><circle cx="12" cy="12" r="9"/><path d="M3 12h18M12 3a14 14 0 010 18M12 3a14 14 0 000 18"/></svg>',
"APPLE":'<svg viewBox="0 0 24 24" fill="currentColor"><path d="M16.37 12.6c-.02-2.3 1.88-3.4 1.96-3.46-1.07-1.56-2.73-1.78-3.32-1.8-1.41-.14-2.76.83-3.48.83-.72 0-1.82-.81-3-.79-1.54.02-2.96.9-3.76 2.27-1.6 2.78-.41 6.9 1.15 9.16.76 1.1 1.67 2.34 2.86 2.3 1.15-.05 1.58-.74 2.97-.74 1.38 0 1.77.74 2.98.72 1.23-.02 2.01-1.12 2.76-2.23.87-1.28 1.23-2.52 1.25-2.58-.03-.01-2.4-.92-2.42-3.66zM14.1 5.85c.63-.77 1.06-1.83.94-2.89-.91.04-2.01.61-2.66 1.37-.58.67-1.1 1.76-.96 2.8 1.01.08 2.05-.52 2.68-1.28z"/></svg>',
"ANDROID":'<svg viewBox="0 0 24 24" fill="currentColor"><path d="M17.6 9.48l1.84-3.18a.38.38 0 00-.66-.38l-1.86 3.22a11.4 11.4 0 00-9.84 0L5.22 5.92a.38.38 0 00-.66.38L6.4 9.48A10.8 10.8 0 001 18h22a10.8 10.8 0 00-5.4-8.52zM7 15.25a1.25 1.25 0 110-2.5 1.25 1.25 0 010 2.5zm10 0a1.25 1.25 0 110-2.5 1.25 1.25 0 010 2.5z"/></svg>',
}
LANGS=["简体中文","繁體中文","English","日本語","한국어","Français","Deutsch","Español","Português","Русский","Italiano","العربية","Türkçe","ไทย","Tiếng Việt","Bahasa Melayu","Bahasa Indonesia","Filipino","हिन्दी","Polski","Čeština","Nederlands","Українська","فارسی","עברית","ខ្មែរ","မြန်မာ","বাংলা","தமிழ்","తెలుగు","मराठी","اردو","ગુજરાતી","粵語"]
assert len(LANGS)==34
tpl=open(os.path.join(os.path.dirname(os.path.abspath(__file__)),'template.html')).read()
tpl=re.sub(r"\{\{([\w.]+)\}\}",lambda m:html.escape(EN[m.group(1)],quote=True),tpl)
faq="".join(f'<details><summary data-i18n="q{n}">{html.escape(EN[f"q{n}"])}</summary><p data-i18n="a{n}">{html.escape(EN[f"a{n}"])}</p></details>' for n in range(1,8))
chips="".join(f"<span>{l}</span>" for l in LANGS)
rep={"@@FAQ@@":faq,"@@CHIPS@@":chips,"@@GH@@":GH,"@@REL@@":REL,"@@DL_MAC@@":DL_MAC,"@@DL_APK@@":DL_APK,
"@@DICT@@":json.dumps(DICT,ensure_ascii=False).replace("</","<\\/")}
for k,v in I.items(): rep["@@I_"+k+"@@"]=v
for k,v in rep.items(): tpl=tpl.replace(k,v)
assert "@@" not in tpl and "{{" not in tpl, re.findall(r"@@\w+@@|\{\{[\w.]+\}\}",tpl)
OUT=os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','public')
open(os.path.join(OUT,'index.html'),'w').write(tpl); print(len(tpl))
