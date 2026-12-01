import { createRequire } from "node:module";
import { writeFile } from "node:fs/promises";
import { dirname, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const require = createRequire(pathToFileURL(join(process.cwd(), "package.json")));
const QRCode = require("qrcode");

const url = "https://macy-pan.online/get/";
const dir = join(dirname(fileURLToPath(import.meta.url)), "..", "get");
const options = {
  errorCorrectionLevel: "H",
  margin: 4,
  color: { dark: "#000000", light: "#ffffff" }
};

const svg = await QRCode.toString(url, { ...options, type: "svg" });
await writeFile(join(dir, "qr.svg"), svg);
await QRCode.toFile(join(dir, "qr.png"), url, { ...options, width: 1200 });
console.log("Wrote get/qr.svg and get/qr.png for " + url);
