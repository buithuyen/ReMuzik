import tailwindcss from '@tailwindcss/vite';
import adapter from '@sveltejs/adapter-static';
import { sveltekit } from '@sveltejs/kit/vite';
import { defineConfig } from 'vite';
// @ts-ignore node types are not installed for this config file (same as `process` below)
import { readFileSync } from 'node:fs';

// Display name: `productName` in src-tauri/tauri.conf.json → `__APP_NAME__` → src/lib/brand.ts.
// Rust reads the same field via build.rs → brand::APP_NAME. Rename = edit that one field.
const productName: string = JSON.parse(
	readFileSync(new URL('../src-tauri/tauri.conf.json', import.meta.url), 'utf8')
).productName;

// On a physical iOS device, `cargo tauri ios dev --host` sets TAURI_DEV_HOST to the Mac's
// LAN IP so the phone can reach the Vite server (localhost would point at the phone itself).
const tauriDevHost = process.env.TAURI_DEV_HOST;

export default defineConfig({
	define: { __APP_NAME__: JSON.stringify(productName) },
	server: {
		port: 5183,
		strictPort: true,
		host: tauriDevHost || false,
		hmr: tauriDevHost
			? { protocol: 'ws', host: tauriDevHost, port: 5183 }
			: undefined
	},
	plugins: [
		{
			name: 'remuzik-dev-referrer-policy',
			configureServer(server) {
				server.middlewares.use((_req, res, next) => {
					res.setHeader('Referrer-Policy', 'no-referrer');
					next();
				});
			}
		},
		tailwindcss(),
		sveltekit({
			alias: { '$lib': 'src/lib' },
			compilerOptions: {
				// Force runes mode for the project, except for libraries. Can be removed in svelte 6.
				runes: ({ filename }) => filename.split(/[/\\]/).includes('node_modules') ? undefined : true
			},
			// SPA fallback so the dynamic /playlist/[id] route resolves on direct load. context/18.
			adapter: adapter({ fallback: 'index.html' })
		})
	]
});
