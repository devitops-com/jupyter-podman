// opencode-web.js PROGRAM FOLDER: takes the web interface out of an OpenCode program, for the image's own build of OpenCode,
// which serves it from a folder (OPENCODE_WEB_DIR). In the program it is the length of an index, the index (JSON: for each
// file where it is and how long), and the files, compressed with Brotli.
const fs = require("fs"), path = require("path"), zlib = require("zlib");
const [program, folder] = process.argv.slice(2);
const data = fs.readFileSync(program);
for (let at = -1; (at = data.indexOf('"app_bg.wasm":[', at + 1)) >= 0; ) {
  const start = data.lastIndexOf('{"', at), end = start + data.readUInt32LE(start - 4);
  let index;
  try { index = JSON.parse(data.subarray(start, end)); } catch { continue; }
  for (const [name, [offset, length]] of Object.entries(index)) {
    const file = path.join(folder, path.join("/", name));
    fs.mkdirSync(path.dirname(file), { recursive: true });
    fs.writeFileSync(file, zlib.brotliDecompressSync(data.subarray(end + offset, end + offset + length)));
  }
  console.log(`${Object.keys(index).length} files`);
  process.exit(0);
}
console.error("no web interface found in " + program);
process.exit(1);
