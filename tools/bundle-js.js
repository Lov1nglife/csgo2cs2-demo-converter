"use strict";

const fs = require("fs");
const path = require("path");
const esbuild = require("esbuild");

async function main() {
  const root = path.resolve(__dirname, "..");
  const distDir = path.join(root, "dist");
  fs.mkdirSync(distDir, { recursive: true });

  const entries = [
    {
      input: path.join(root, "src", "parse-csgo-demo.js"),
      output: path.join(distDir, "parse-csgo-demo.bundle.js")
    },
    {
      input: path.join(root, "src", "export-csgo-to-dtr.js"),
      output: path.join(distDir, "export-csgo-to-dtr.bundle.js")
    }
  ];

  for (const item of entries) {
    await esbuild.build({
      entryPoints: [item.input],
      outfile: item.output,
      bundle: true,
      platform: "node",
      target: "node18",
      format: "cjs",
      minify: false,
      sourcemap: false,
      legalComments: "none",
      logLevel: "info"
    });
    const st = fs.statSync(item.output);
    console.log(`Bundled ${path.relative(root, item.output)} (${(st.size / 1024).toFixed(1)} KiB)`);
  }
}

main().catch(err => {
  console.error(err && err.stack ? err.stack : String(err));
  process.exit(1);
});
