// Bundles the API into dist/server.js.
//
// The workspace packages (@wellness/db, shared, embeddings) ship TypeScript
// source, not JS, so `tsc` output alone can't run under plain Node: it would
// import ./src/index.ts at runtime. Bundling inlines them. Every third-party
// package stays external and is loaded from node_modules, because several are
// native (argon2, onnxruntime, sharp) and can't be bundled anyway.
import { build } from "esbuild";

await build({
  entryPoints: ["src/server.ts"],
  outfile: "dist/server.js",
  bundle: true,
  platform: "node",
  format: "esm",
  target: "node22",
  sourcemap: true,
  logLevel: "info",
  plugins: [
    {
      name: "external-node-modules",
      setup(b) {
        // Bare specifiers (fastify, node:fs, ...) are external; relative paths
        // and @wellness/* are bundled.
        b.onResolve({ filter: /^[^./]/ }, (args) =>
          args.path.startsWith("@wellness/") ? undefined : { path: args.path, external: true },
        );
      },
    },
  ],
});
