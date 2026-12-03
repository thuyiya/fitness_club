# Build context is the repo root so workspace packages resolve (see /.dockerignore).
#
# Debian, not Alpine: onnxruntime-node (semantic search embeddings) only ships
# glibc binaries, so on musl the first search request would crash.
FROM node:22-bookworm-slim AS base
RUN corepack enable
WORKDIR /repo

# Full install + esbuild bundle. --filter keeps the two Expo apps' dependency
# trees (most of the lockfile) out of the image.
FROM base AS build
COPY . .
RUN pnpm install --frozen-lockfile --filter "@wellness/api..."
RUN pnpm --filter @wellness/api build

# Production dependencies only: what dist/server.js imports at runtime.
FROM base AS prod-deps
COPY . .
RUN pnpm install --frozen-lockfile --prod --filter "@wellness/api..."

FROM base AS runtime
ENV NODE_ENV=production
COPY --from=prod-deps /repo/node_modules ./node_modules
COPY --from=prod-deps /repo/apps/api ./apps/api
COPY --from=build /repo/apps/api/dist ./apps/api/dist
WORKDIR /repo/apps/api

# Bake the embedding model (~90MB) into the image. Otherwise every fresh
# container downloads it from Hugging Face on its first search request, and a
# Hugging Face outage takes search down with it.
RUN node --input-type=module -e "import { pipeline } from '@huggingface/transformers'; \
  const p = await pipeline('feature-extraction', 'Xenova/all-MiniLM-L6-v2', { dtype: 'fp32' }); \
  await p('warm up');"

USER node
EXPOSE 3000
HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
  CMD node -e "fetch('http://127.0.0.1:3000/health').then(r => process.exit(r.ok ? 0 : 1)).catch(() => process.exit(1))"
CMD ["node", "--enable-source-maps", "dist/server.js"]
