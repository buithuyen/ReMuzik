// **Rename the app:** edit `productName` in src-tauri/tauri.conf.json (one field).
// Vite injects it as `__APP_NAME__`; Rust gets the same via build.rs → brand::APP_NAME.
// Locales use `{app}` and `t()` fills it from here.
const raw =
	typeof __APP_NAME__ === 'string' && __APP_NAME__.trim() ? __APP_NAME__.trim() : 'ReMuzik';

/** User-facing app name (may include spaces). */
export const APP_NAME = raw;
