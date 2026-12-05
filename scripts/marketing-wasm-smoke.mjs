// Renders docs/public/marketing/examples/basic.json with the WebAssembly package in Node.js
// and checks the result is a JPEG. Run `npm install` in the package folder first.
//
//   node scripts/marketing-wasm-smoke.mjs <package dir> <font file> [output.jpg]
import { readFile, writeFile } from "node:fs/promises";
import path from "node:path";
import { pathToFileURL } from "node:url";

const [packageDir, fontPath, output] = process.argv.slice(2);
if (!packageDir || !fontPath) {
  console.error("usage: node scripts/marketing-wasm-smoke.mjs <package dir> <font file> [output.jpg]");
  process.exit(64);
}
const packageURL = pathToFileURL(path.resolve(packageDir) + "/");
const { instantiate } = await import(new URL("instantiate.js", packageURL));
const { defaultNodeSetup } = await import(new URL("platforms/node.js", packageURL));

const marketing = path.join(import.meta.dirname, "../docs/public/marketing");
const examples = path.join(marketing, "examples");

let started = performance.now();
await instantiate(await defaultNodeSetup());
console.log(`instantiate: ${Math.round(performance.now() - started)} ms`);

const api = globalThis.appitoolMarketing;
const fields = api.schema();
if (!fields.some((field) => field.document === "layout") || !fields.some((field) => field.document === "content")) {
  throw new Error("schema() did not return layout and content fields");
}

const layout = await readFile(path.join(marketing, "layouts/large-header.json"), "utf8");
const contentText = await readFile(path.join(examples, "basic.json"), "utf8");
const content = JSON.parse(contentText);
const names = [
  ...content.images.map((image) => image.path),
  content.bg_image?.path, content.bezel?.path, content.laurel?.leading, content.laurel?.trailing,
].filter(Boolean);
const files = {};
for (const name of names) files[name] = new Uint8Array(await readFile(path.join(examples, name)));

started = performance.now();
const result = await api.render(layout, contentText, { font: new Uint8Array(await readFile(fontPath)), files });
console.log(`render: ${Math.round(performance.now() - started)} ms, JPEG ${result.jpeg.length} bytes`);
console.log("warnings:", result.warnings);
if (result.jpeg[0] !== 0xff || result.jpeg[1] !== 0xd8 || result.jpeg.length < 10_000) {
  throw new Error("render() did not return a JPEG");
}
if (output) await writeFile(output, result.jpeg);

let rejected = false;
try {
  await api.render("{}", contentText, { font: fontPath });
} catch (error) {
  rejected = true;
  console.log("invalid layout rejected:", String(error?.message ?? error).split("\n")[0]);
}
if (!rejected) throw new Error("render() accepted an invalid layout");
console.log("ok");
process.exit(0);
