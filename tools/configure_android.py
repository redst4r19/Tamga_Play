from pathlib import Path
import xml.etree.ElementTree as ET
import shutil

p = Path('android/app/src/main/AndroidManifest.xml')
ns = 'http://schemas.android.com/apk/res/android'
A = lambda name: '{' + ns + '}' + name
ET.register_namespace('android', ns)
tree = ET.parse(p)
root = tree.getroot()
app = root.find('application')
assert app is not None
app.set(A('label'), 'Tamga Play')
app.set(A('banner'), '@drawable/tamga_tv_banner')
app.set(A('usesCleartextTraffic'), 'true')  # preserve HTTP IPTV compatibility
if not any(e.get(A('name')) == 'android.permission.INTERNET' for e in root.findall('uses-permission')):
    root.insert(0, ET.Element('uses-permission', {A('name'): 'android.permission.INTERNET'}))
for name in ('android.hardware.touchscreen', 'android.software.leanback'):
    el = next((e for e in root.findall('uses-feature') if e.get(A('name')) == name), None)
    if el is None: el = ET.SubElement(root, 'uses-feature')
    el.set(A('name'), name)
    el.set(A('required'), 'false')
activities = app.findall('activity')
activity = next((a for a in activities if any(
    any(c.get(A('name')) == 'android.intent.category.LAUNCHER' for c in f.findall('category'))
    for f in a.findall('intent-filter'))), None)
if activity is None: raise RuntimeError('Phone launcher activity not found')
if not any(any(c.get(A('name')) == 'android.intent.category.LEANBACK_LAUNCHER' for c in f.findall('category')) for f in activity.findall('intent-filter')):
    f = ET.SubElement(activity, 'intent-filter')
    ET.SubElement(f, 'action', {A('name'): 'android.intent.action.MAIN'})
    ET.SubElement(f, 'category', {A('name'): 'android.intent.category.LEANBACK_LAUNCHER'})
res = Path('android/app/src/main/res/drawable-nodpi'); res.mkdir(parents=True, exist_ok=True)
shutil.copyfile('tv_assets/tamga_tv_banner.png', res/'tamga_tv_banner.png')
for path in Path('launcher_icons').glob('mipmap-*/ic_launcher.png'):
    dest = Path('android/app/src/main/res')/path.parent.name/'ic_launcher.png'
    dest.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(path, dest)
tree.write(p, encoding='utf-8', xml_declaration=True)
print('Configured TV and phone launcher, label, icons and banner')
