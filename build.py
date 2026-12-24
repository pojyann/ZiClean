import sys
cs=open('src/helper.cs',encoding='utf-8').read()
ps=open('src/main.ps1',encoding='utf-8').read()
assert "'@" not in cs
import json
en=json.load(open('src/en.json',encoding='utf-8'))
q=lambda x:"'"+x.replace("'","''")+"'"
dict_lines='\n'.join('    '+q(k)+' = '+q(v) for k,v in en.items())
out=ps.replace('#__HELPER_CS__',cs.rstrip('\n')).replace('#__EN_DICT__',dict_lines)
out=out.replace('\r\n','\n').replace('\n','\r\n')
open('build/CleanerApp.ps1','w',encoding='utf-8-sig',newline='').write(out)
bat='@echo off\r\nstart "" "%SystemRoot%\\System32\\WindowsPowerShell\\v1.0\\powershell.exe" -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File "%~dp0CleanerApp.ps1"\r\n'
open('build/啟動ZiClean.bat','w',encoding='ascii',newline='').write(bat)
