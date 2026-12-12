import { defineConfig } from "vite";

export default defineConfig({
  server: {
    host: "127.0.0.1", port: 5173, strictPort: true,
    fs: { allow: [".."] },
    proxy: {
      "/rpc": { target: "http://127.0.0.1:4174", headers: { authorization: "Bearer demo-alice" } }
    }
  }
});
