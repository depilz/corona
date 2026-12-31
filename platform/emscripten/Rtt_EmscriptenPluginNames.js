//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md 
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

// Names that Emscripten 2 gave to the page and Emscripten 5 no longer gives, kept for the JS plugins that use them.
// The others of that kind are still in Emscripten: gmake/build_app.sh asks for them.
var pluginNamesLibrary =
{
	$jsOldPluginNames__deps: ['$addRunDependency', '$asyncLoad', '$Browser', '$FS_createDataFile', '$PATH', '$PATH_FS', '$preloadPlugins',
		'$removeRunDependency'],
	$jsOldPluginNames__postset: 'jsOldPluginNames();',
	$jsOldPluginNames: function () {
		// The memory gets another buffer each time it grows. A page variable called `buffer`, made before or after this, stays what the page says.
		Reflect.defineProperty(window, 'buffer', {
			configurable: true,
			enumerable: true,
			get: function () { return wasmMemory ? wasmMemory.buffer : undefined; },
			set: function (value) {
				Object.defineProperty(window, 'buffer', { configurable: true, enumerable: true, writable: true, value: value });
			}
		});

		// What the .wasm exports. Its short names change with each build of the template, as they always did.
		Object.defineProperty(Module, 'asm', { configurable: true, enumerable: true, get: function () { return wasmExports; } });

		// The page has always started the app by the time a script can call this, and it never started it twice.
		Module['run'] = function () {
			if (runDependencies > 0) {
				return;
			}
			preRun();
			if (runDependencies == 0 && Module['setStatus']) {
				Module['setStatus']('Running...');
				setTimeout(function () {
					setTimeout(function () { Module['setStatus'](''); }, 1);
				}, 1);
			}
		};

		Module['preloadedImages'] = Browser.preloadedImages;
		Module['preloadedAudios'] = Browser.preloadedAudios;

		// Emscripten's own one makes every file later, and hands bytes in a .webp to the browser, which may not read that format.
		Module['FS_createPreloadedFile'] = function (parent, name, url, canRead, canWrite, onload, onerror, dontCreateFile, canOwn, preFinish) {
			Browser.init();
			var path = name ? PATH_FS.resolve(PATH.join2(parent, name)) : parent;
			var dependency = 'cp ' + path;
			var create = function (bytes) {
				if (preFinish) preFinish();
				if (!dontCreateFile) FS_createDataFile(parent, name, bytes, canRead, canWrite, canOwn);
				if (onload) onload();
				removeRunDependency(dependency);
			};
			var fail = function () {
				if (onerror) onerror();
				removeRunDependency(dependency);
			};
			var prepare = function (bytes) {
				var plugin = !/\.webp$/i.test(path) && preloadPlugins.find(function (p) { return p['canHandle'](path); });
				if (plugin) {
					plugin['handle'](bytes, path).then(create, fail);
				} else {
					create(bytes);
				}
			};
			addRunDependency(dependency);
			if (typeof url == 'string') {
				asyncLoad(url).then(prepare, onerror && function () { onerror(); });
			} else {
				prepare(url);
			}
		};
	}
};

mergeInto(LibraryManager.library, pluginNamesLibrary);
