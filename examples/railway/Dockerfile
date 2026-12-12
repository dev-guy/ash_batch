FROM node:24-bookworm-slim AS react
WORKDIR /build
COPY examples/react/package.json examples/react/package-lock.json ./examples/react/
RUN npm --prefix examples/react ci --no-audit --no-fund
COPY examples/react ./examples/react
COPY examples/todos ./examples/todos
RUN npm --prefix examples/react run build -- --base=/react-demo/

FROM ghcr.io/livebook-dev/livebook:0.19.12


WORKDIR /opt/ashbatch
ENV MIX_ENV=test ERL_FLAGS="+S 2:2 +SDcpu 1 +SDio 1"
COPY mix.exs mix.lock ./
COPY config ./config
RUN mix deps.get --only test
COPY lib ./lib
COPY test/support ./test/support
COPY priv ./priv
COPY examples/railway ./examples/railway
COPY --from=react /build/examples/react/dist ./examples/react/dist
RUN mix compile && install -m 0755 examples/railway/start.sh /usr/local/bin/start-ashbatch-demo
HEALTHCHECK --interval=10s --timeout=4s --retries=12 CMD wget -q -O /dev/null "http://127.0.0.1:${PORT:-8080}/public/health" || exit 1
EXPOSE 8080
CMD ["/usr/local/bin/start-ashbatch-demo"]
