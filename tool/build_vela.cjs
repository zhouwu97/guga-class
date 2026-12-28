// From the repository root, install aiot-toolkit@2.0.5 under build/wear-sdk.
// The toolkit ignores any project whose path includes a 'build' directory.
const { join, resolve } = require('node:path')
const { copyFileSync, existsSync, mkdirSync, readFileSync, writeFileSync } = require('node:fs')
const { execFileSync } = require('node:child_process')
const root = resolve(__dirname, '..')
const dir = join(root, 'output/vela-tool')
const modules = join(root, 'build/wear-sdk/node_modules')
const source = join(root, 'assets/vela')
const tool = join(modules, 'aiot-toolkit/lib/bin.js')
const opt = { cwd: dir, env: { ...process.env, NODE_PATH: modules }, stdio: 'inherit' }
if (require(join(modules, 'aiot-toolkit/package.json')).version !== '2.0.5') throw Error('Expected aiot-toolkit 2.0.5')
for (const folder of ['src/common', 'src/pages/index', 'sign']) mkdirSync(join(dir, folder), { recursive: true })

// A local, untracked key only for compiling and testing our own demo.
if (!existsSync(join(dir, 'sign/private.pem')) && !existsSync(join(dir, 'sign/certificate.pem'))) {
  execFileSync(process.env.OPENSSL || 'openssl', [
    'req','-x509','-newkey','rsa:2048','-nodes','-keyout','sign/private.pem',
    '-out','sign/certificate.pem','-days','3650','-subj','/CN=Guga Test'
  ], opt)
}
writeFileSync(join(dir,'package.json'), JSON.stringify({name:'guga-wrist',private:true,devDependencies:{'aiot-toolkit':'2.0.5'}}))
copyFileSync(join(root,'ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-60x60@2x.png'),join(dir,'src/common/icon.png'))
for (const file of ['app.ux','manifest.json','index.ux']) {
  if (file === 'index.ux') {
    const agenda = readFileSync(join(root,'assets/mi_band_7/agenda.js'),'utf8')
    const page = readFileSync(join(source,file),'utf8').replace('/* GUGA_AGENDA */', () => agenda)
    writeFileSync(join(dir,'src/pages/index',file),page)
  } else copyFileSync(join(source,file),join(dir,'src',file))
}
execFileSync(process.execPath,[tool,'release'],opt)
for (const file of ['app.js','index.js']) {
  const built=readFileSync(join(dir,'build',file==='index.js'?'pages/index':'',file))
  if(file==='index.js' && !built.includes('"GUGA_SCHEDULE_V1"')) throw Error('Missing schedule marker')
  if(process.argv.includes('--check')) {
    if (!built.equals(readFileSync(join(source,file)))) throw Error(file+' is out of date')
  } else {
    writeFileSync(join(source,file),built)
  }
}
