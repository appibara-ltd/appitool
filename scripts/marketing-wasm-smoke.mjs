// Renders docs/public/marketing/examples/basic.json and spans.json (styled spans, centered
// text, rounded corners, a drop shadow) with the WebAssembly package in Node.js and checks
// the results are JPEGs. Run `npm install` in the package folder first.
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

const font = new Uint8Array(await readFile(fontPath));

// Renders an example content file with a layout, passing its images through `files`.
async function render(layoutName, contentName, change = (content) => content, options = {}) {
  const layout = await readFile(path.join(marketing, "layouts", layoutName), "utf8");
  const content = change(JSON.parse(await readFile(path.join(examples, contentName), "utf8")));
  const contentText = JSON.stringify(content);
  const names = [
    ...(content.images ?? []).flatMap((image) => [image.path, image.bezel]),
    content.bg_image?.path, content.bezel?.path, content.laurel?.leading, content.laurel?.trailing,
  ].filter((name) => name && name !== "none");
  const files = {};
  for (const name of names) files[name] = new Uint8Array(await readFile(path.join(examples, name)));

  const started = performance.now();
  const result = await api.render(layout, contentText, { font, files, ...options });
  if (options.rawPixels) {
    console.log(`render ${contentName} as pixels: ${Math.round(performance.now() - started)} ms`);
    if (result.format !== "rgba" || result.width !== content.width || result.height !== content.height || result.image.length !== content.width * content.height * 4) {
      throw new Error(`render() did not return the pixels of ${contentName}`);
    }
    return { result, contentText };
  }
  console.log(`render ${contentName}: ${Math.round(performance.now() - started)} ms, JPEG ${result.jpeg.length} bytes`);
  console.log("warnings:", result.warnings);
  if (result.jpeg[0] !== 0xff || result.jpeg[1] !== 0xd8 || result.jpeg.length < 10_000) {
    throw new Error(`render() did not return a JPEG for ${contentName}`);
  }
  return { result, contentText };
}

const { result, contentText } = await render("large-header.json", "basic.json");
if (output) await writeFile(output, result.jpeg);
await render("centered-shadow.json", "spans.json");

// The same image as pixels.
await render("large-header.json", "basic.json", undefined, { rawPixels: true });

// A named font (the same file under another name), and a name that doesn't exist.
const named = (content) => ({ ...content, header: [{ text: "Named " }, { text: "font", font: "accent", scale: 1.5 }] });
await render("large-header.json", "basic.json", named, { fonts: { accent: font } });
let unknownFont = "";
try {
  await render("large-header.json", "basic.json", named);
} catch (error) {
  unknownFont = String(error?.message ?? error);
}
if (!unknownFont.includes("is not a named font")) throw new Error(`an unknown font name was not rejected: ${unknownFont}`);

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
