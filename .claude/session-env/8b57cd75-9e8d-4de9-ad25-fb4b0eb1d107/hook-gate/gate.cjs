'use strict'
const fs = require('fs')
const { runMain } = require('module')
if (runMain.name !== 'executeUserEntryPoint' || process.permission) process.exit(2)
delete require.cache[__filename]
delete process.mainModule
process.argv.splice(1, 2, require('path').resolve(process.argv[2]))
fs.writeSync(1, '.')
const byte = Buffer.alloc(1)
for (;;) {
  try {
    if (fs.readSync(0, byte, 0, 1, null) === 1 && byte.toString() === ' ') break
  } catch (error) {
    if (error.code === 'EAGAIN') {
      Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 1)
      continue
    }
  }
  process.reallyExit(2)
}
runMain()
