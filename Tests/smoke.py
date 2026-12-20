"""Install on two Apple simulators using only the built-in sample."""
import sys, json, subprocess, pathlib, plistlib, time
def x(*args,timeout=210):
    return subprocess.check_output(['xcrun','simctl',*map(str,args)],timeout=timeout,text=True)
app=pathlib.Path(sys.argv[1]).resolve()
bundle=plistlib.loads((app/'Info.plist').read_bytes())['CFBundleIdentifier']
available=json.loads(x('list','devices','available','-j'))['devices']
screens=pathlib.Path('Screens')
screens.mkdir(exist_ok=True)
for product in ('iPhone','iPad'):
    options=[d for sdk,devices in available.items() if '.iOS-' in sdk for d in devices if d['name'].startswith(product)]
    if not options:
        print(list(available));raise SystemExit('No '+product+' simulator')
    picked=next((d for d in options if d['name'] in ('iPhone 16 Pro','iPad Pro 11-inch (M4)','iPhone 17 Pro')),options[-1])
    print('Testing',picked['name'],flush=True)
    dev=picked['udid']
    x('bootstatus',dev,'-b',timeout=420)
    try:
        x('install',dev,app)
        for mode,arguments in [('Library',[]),('Reader',['-UITestDemo']),
                               ('ClassicHome',['-ClassicDemo']),
                               ('ClassicReading',['-ClassicDemo','-UITestDemo']),
                               ('ClassicSlots',['-ClassicDemo','-ClassicSlots']),
                               ('ClassicWide',['-ClassicDemo','-UITestDemo','-ClassicLandscape']),
                               ('ClassicTitleWide',['-ClassicDemo','-ClassicLandscape'])]:
            result=x('launch','--terminate-running-process',dev,bundle,*arguments)
            pid=result.strip().split(':')[-1].strip()
            print(mode,pid,flush=True)
            assert pid.isdigit()
            time.sleep(5)
            x('io',dev,'screenshot',screens/(product+'-'+mode+'.png'))
            listing=x('spawn',dev,'launchctl','list')
            matches=[line for line in listing.splitlines() if bundle in line and line.split()[0]==pid]
            if not matches:
                print([line for line in listing.splitlines() if bundle in line])
                raise RuntimeError('The app stopped before its screenshot')
            x('terminate',dev,bundle)
        (screens/(product+'.txt')).write_text(picked['name']+'\n')
        if product=='iPhone':
            pathlib.Path('phone-udid').write_text(dev)
        else:
            pathlib.Path('tablet-udid').write_text(dev)
    finally:
        if product!='iPhone':
            x('shutdown',dev)

