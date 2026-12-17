package {
	import flash.display.Bitmap;
	import flash.display.BitmapData;
	import flash.display.Sprite;
	import flash.display.StageAlign;
	import flash.display.StageScaleMode;
	import flash.events.Event;
	import flash.events.IOErrorEvent;
	import flash.events.KeyboardEvent;
	import flash.events.MouseEvent;
	import flash.events.ProgressEvent;
	import flash.events.SampleDataEvent;
	import flash.events.SecurityErrorEvent;
	import flash.geom.Rectangle;
	import flash.media.Sound;
	import flash.net.SharedObject;
	import flash.net.URLLoader;
	import flash.net.URLLoaderDataFormat;
	import flash.net.URLRequest;
	import flash.text.TextField;
	import flash.text.TextFormat;
	import flash.utils.ByteArray;
	import flash.utils.getTimer;
	import isle.CModule;
	import flash.sampler.*;

	[SWF(width="640", height="480", frameRate="60", backgroundColor="#000000")]
	public class Main extends Sprite {
		private static const WIDTH:int = 640;
		private static const HEIGHT:int = 480;

		private var status:TextField;
		private var screen:BitmapData = new BitmapData(WIDTH, HEIGHT, false, 0);
		private var view:Bitmap = new Bitmap();
		private var save:SharedObject;
		private var files:Array = [];
		private var fileIndex:int = 0;
		private var bytesDone:Number = 0;
		private var bytesTotal:Number = 0;
		private var symbols:Object = {};
		private var scratch:int;
		private var buttons:int = 0;
		private var lastX:int = 0;
		private var lastY:int = 0;
		private var frames:int = 0;
		private var busy:int = 0;
		private var drawn:int = 0;
		private var since:int = 0;
		private var warp:Boolean = false;
		private var warped:int = 0;
		private var area:int = 0;
		private var drive:Boolean = false;
		private var turning:Boolean = true;
		private var meter:TextField;
		private var meterFrames:int = 0;
		private var meterSince:int = 0;
		private var overrides:String = "";
		private var sound:Sound;
		private var gpu:Gpu;
		private var forceSoftware:Boolean = false;
		private var self:Object = {};
		private var total:Object = {};
		private var samples:int = 0;
		private var profiling:Boolean = false;

		private function profile():void {
			if (!profiling) {
				return;
			}
			var age:int = getTimer() - warped;
			if (age < 4000) {
				return;
			}
			pauseSampling();
			for each (var s:* in getSamples()) {
				if (s.stack && s.stack.length) {
					samples++;
					self[s.stack[0].name] = (self[s.stack[0].name] || 0) + 1;
					var seen:Object = {};
					for each (var f:StackFrame in s.stack) {
						if (!seen[f.name]) {
							seen[f.name] = true;
							total[f.name] = (total[f.name] || 0) + 1;
						}
					}
				}
			}
			clearSamples();
			if (age > 14000) {
				profiling = false;
				for each (var table:Object in [self, total]) {
					var rows:Array = [];
					for (var name:String in table) {
						rows.push({n: name, c: table[name]});
					}
					rows.sortOn("c", Array.NUMERIC | Array.DESCENDING);
					trace("PROF ---- " + (table == self ? "self" : "total") + " of " + samples);
					for each (var r:Object in rows.slice(0, 45)) {
						trace("PROF " + (100 * r.c / samples).toFixed(1) + "% " + r.n);
					}
				}
				trace("__DONE__ OK");
				return;
			}
			startSampling();
		}

		public function Main() {
			if (stage) {
				start();
			}
			else {
				addEventListener(Event.ADDED_TO_STAGE, start);
			}
		}

		// The C runtime reads the clock through this.
		public function now():int {
			return getTimer();
		}

		// The C runtime reads the picture back through this.
		public function readback(address:int):void {
			CModule.ram.position = address;
			gpu.read(CModule.ram);
		}

		private function start(e:Event = null):void {
			CModule.rootSprite = this;
			stage.scaleMode = StageScaleMode.SHOW_ALL;
			stage.align = "";

			addChild(view);
			view.bitmapData = screen;

			status = new TextField();
			status.defaultTextFormat = new TextFormat("_sans", 14, 0xFFFFFF, null, null, null, null, null, "center");
			status.width = WIDTH - 40;
			status.height = 200;
			status.x = 20;
			status.y = 200;
			status.wordWrap = true;
			status.selectable = false;
			status.mouseEnabled = false;
			addChild(status);
			say("Loading...");

			// The release SWF has to run alone, from a folder Flash does not
			// trust, so it reads no files.
			if (bakedFiles()) {
				loadList();
				return;
			}

			// harness.txt only exists while testing (scripts/flash/island.sh).
			var harness:URLLoader = new URLLoader();
			harness.addEventListener(Event.COMPLETE, function(e:Event):void {
				warp = true;
				drive = String(harness.data).indexOf("drive") >= 0;
				forceSoftware = String(harness.data).indexOf("software") >= 0;
				profiling = String(harness.data).indexOf("profile") >= 0;
				var spot:Array = String(harness.data).match(/^area (\d+)/m);
				area = spot ? int(spot[1]) : 0;
				// "Key = value" lines override game settings.
				overrides = String(harness.data).split("\n").filter(function(line:String, i:int, a:Array):Boolean {
					return line.indexOf("=") > 0;
				}).join("\n");
				loadList();
			});
			harness.addEventListener(IOErrorEvent.IO_ERROR, function(e:Event):void {
				loadList();
			});
			harness.load(new URLRequest("harness.txt"));
		}

		// The release build overrides this with the game files baked into the
		// SWF, as {path, size, data:Class} entries.
		protected function bakedFiles():Array {
			return null;
		}

		private function loadList():void {
			var baked:Array = bakedFiles();
			if (baked) {
				for each (var entry:Object in baked) {
					files.push(entry);
					bytesTotal += entry.size;
				}
				begin();
				return;
			}
			var list:URLLoader = loader("gamedata.txt", URLLoaderDataFormat.TEXT);
			list.addEventListener(Event.COMPLETE, onList);
		}

		// Skip to the island and, for benchmarks, walk a fixed route: forward,
		// turn, forward, and so on.
		private function steer():void {
			if (warp && call("flash_warp", area)) {
				warp = false;
				warped = getTimer();
				trace("ISLE warped to the island");
			}
			if (drive && warped) {
				// Timed rather than counted in frames, so the route does not
				// depend on the frame rate.
				var turn:Boolean = (getTimer() - warped) % 4500 >= 3000;
				if (turn != turning) {
					turning = turn;
					call("flash_key", 0x40000052, 82, turn ? 0 : 1, 0);
					call("flash_key", 0x4000004F, 79, turn ? 1 : 0, 0);
				}
			}
		}

		// Frame rate on screen while testing: release players have no trace log.
		private function measure(drew:Boolean):void {
			if (!meter) {
				meter = new TextField();
				meter.defaultTextFormat = new TextFormat("_sans", 24, 0xFFFF00, true);
				meter.width = 110;
				meter.height = 30;
				meter.selectable = false;
				meter.mouseEnabled = false;
				meter.background = true;
				meter.backgroundColor = 0;
				addChild(meter);
				meterSince = getTimer();
			}
			if (drew) {
				meterFrames++;
			}
			var elapsed:int = getTimer() - meterSince;
			if (elapsed >= 3000) {
				meter.text = (meterFrames * 1000 / elapsed).toFixed(1) + " fps";
				meterSince += elapsed;
				meterFrames = 0;
			}
		}

		private function loader(url:String, format:String):URLLoader {
			var l:URLLoader = new URLLoader();
			l.dataFormat = format;
			l.addEventListener(IOErrorEvent.IO_ERROR, function(e:Event):void {
				fail("Could not read " + url + "\nRun: make flash GAMEDATA=/path/to/your/LEGO/Island");
			});
			l.addEventListener(SecurityErrorEvent.SECURITY_ERROR, function(e:Event):void {
				fail("Flash blocked " + url + "\nStart the game with: make flash-run");
			});
			l.load(new URLRequest(url));
			return l;
		}

		private function say(message:String):void {
			status.text = message;
		}

		private function fail(message:String):void {
			removeEventListener(Event.ENTER_FRAME, onFrame);
			status.background = true;
			status.backgroundColor = 0x400000;
			say(message);
			trace("__DONE__ FAIL " + message);
		}

		// gamedata.txt has one "size<TAB>path" line per game file.
		private function onList(e:Event):void {
			for each (var line:String in String(URLLoader(e.target).data).split("\n")) {
				var tab:int = line.indexOf("\t");
				if (tab > 0) {
					files.push({size: Number(line.substr(0, tab)), path: line.substr(tab + 1)});
					bytesTotal += files[files.length - 1].size;
				}
			}
			begin();
		}

		private function begin():void {
			addDirectory("/isle");
			addDirectory("/isle/data");
			addDirectory("/isle/save");
			loadNext();
		}

		// Stage3D draws the game where there is a GPU. Its layer is behind the
		// display list, so the software picture is removed.
		private function startGraphics():void {
			if (forceSoftware) {
				addEventListener(Event.ENTER_FRAME, boot);
				return;
			}
			// Stage3D does not follow SHOW_ALL scaling; Gpu letterboxes itself.
			stage.scaleMode = StageScaleMode.NO_SCALE;
			stage.align = StageAlign.TOP_LEFT;
			var created:Gpu = new Gpu(stage, function(available:Boolean):void {
				if (available) {
					gpu = created;
					removeChild(view);
					stage.addEventListener(Event.RESIZE, function(e:Event):void {
						gpu.resize();
					});
				}
				else {
					stage.scaleMode = StageScaleMode.SHOW_ALL;
					stage.align = "";
				}
				addEventListener(Event.ENTER_FRAME, boot);
			});
		}

		private function loadNext():void {
			if (fileIndex == files.length) {
				say("Starting...");
				startGraphics();
				return;
			}
			var entry:Object = files[fileIndex];
			if (entry.data) {
				// One per frame, so that the progress text is drawn.
				addEventListener(Event.ENTER_FRAME, function unpack(e:Event):void {
					removeEventListener(Event.ENTER_FRAME, unpack);
					added(entry, new entry.data());
				});
				return;
			}
			var l:URLLoader = loader("gamedata/" + escapePath(entry.path), URLLoaderDataFormat.BINARY);
			l.addEventListener(ProgressEvent.PROGRESS, function(p:ProgressEvent):void {
				progress(bytesDone + p.bytesLoaded);
			});
			l.addEventListener(Event.COMPLETE, function(done:Event):void {
				added(entry, ByteArray(l.data));
			});
		}

		private function added(entry:Object, data:ByteArray):void {
			addFile("/isle/data/" + String(entry.path).toLowerCase(), data);
			bytesDone += entry.size;
			progress(bytesDone);
			fileIndex++;
			loadNext();
		}

		private function escapePath(path:String):String {
			return path.split("/").map(function(part:String, i:int, a:Array):String {
				return encodeURIComponent(part);
			}).join("/");
		}

		private function progress(done:Number):void {
			say("Loading game files... " + int(100 * done / Math.max(1, bytesTotal)) + "%");
		}

		private function addDirectory(path:String):void {
			if (!CModule.vfs.getFileHandleFromPath(path)) {
				CModule.vfs.addDirectory(path);
			}
		}

		private function addFile(path:String, data:ByteArray):void {
			for (var slash:int = path.indexOf("/", 1); slash > 0; slash = path.indexOf("/", slash + 1)) {
				addDirectory(path.substr(0, slash));
			}
			CModule.vfs.addFile(path, data);
		}

		private function restoreSaves():void {
			save = SharedObject.getLocal("isle-flash", "/");
			var stored:Object = save.data.files || {};
			for (var path:String in stored) {
				if (path != "/isle/save/isle.ini") {
					addFile(path, stored[path]);
				}
			}
			var values:Object = {
				"diskpath": "/isle/data", "cdpath": "/isle/data", "mediapath": "/isle/data",
				"savepath": "/isle/save", "Full Screen": "false", "Exclusive Full Screen": "false",
				"3DSound": "true", "Music": "true",
				// Caps the game at 30 frames per second, as turning speed rises
				// with the frame rate. 30ms is two of the player's 60Hz frames.
				"Frame Delta": "30"
			};
			for each (var line:String in overrides.split("\n")) {
				var at:int = line.indexOf("=");
				if (at > 0) {
					values[trim(line.substr(0, at))] = trim(line.substr(at + 1));
				}
			}
			var text:String = "[isle]\n";
			for (var key:String in values) {
				text += key + " = " + values[key] + "\n";
			}
			var ini:ByteArray = new ByteArray();
			ini.writeUTFBytes(text);
			addFile("/isle/save/isle.ini", ini);
		}

		private function trim(value:String):String {
			return value.replace(/^\s+|\s+$/g, "");
		}

		private function call(name:String, ...args):int {
			var symbol:int = symbols[name] || (symbols[name] = CModule.getPublicSymbol(name));
			return CModule.callI(symbol, Vector.<int>(args));
		}

		private function boot(e:Event):void {
			removeEventListener(Event.ENTER_FRAME, boot);
			try {
				restoreSaves();
				scratch = CModule.malloc(16);
				if (gpu) {
					call("flash_gpu_enable");
				}
				var result:int = call("flash_boot");
				if (result != 0) {
					fail("The game failed to start. See the trace log for details.");
					return;
				}
			}
			catch (error:*) {
				fail("Crashed while starting: " + describe(error));
				return;
			}
			say("");
			stage.addEventListener(MouseEvent.MOUSE_MOVE, onMouseMove);
			stage.addEventListener(MouseEvent.MOUSE_DOWN, onMouseDown);
			stage.addEventListener(MouseEvent.MOUSE_UP, onMouseUp);
			stage.addEventListener(KeyboardEvent.KEY_DOWN, onKey);
			stage.addEventListener(KeyboardEvent.KEY_UP, onKey);
			since = getTimer();
			addEventListener(Event.ENTER_FRAME, onFrame);
			sound = new Sound();
			sound.addEventListener(SampleDataEvent.SAMPLE_DATA, onSample);
			sound.play();
		}

		private function describe(error:*):String {
			return error is Error && error.getStackTrace() ? error.getStackTrace() : String(error);
		}

		private function onFrame(e:Event):void {
			var began:int = getTimer();
			try {
				if (call("flash_frame") != 0) {
					fail("The game has exited.");
					return;
				}
				steer();
				var drew:Boolean = present();
				if (drew) {
					drawn++;
				}
				if (warped) {
					measure(drew);
					profile();
				}
				storeSaves();
			}
			catch (error:*) {
				fail("The game crashed: " + describe(error));
				return;
			}
			var now:int = getTimer();
			busy += now - began;
			if (++frames % 150 == 0) {
				trace("ISLE frame " + frames + ": " + Math.round(drawn * 1000 / (now - since)) + " fps, " +
					(busy / 150).toFixed(1) + "ms per frame");
				since = now;
				drawn = 0;
				busy = 0;
			}
		}

		// Returns whether the game had a new frame to show.
		private function present():Boolean {
			if (gpu) {
				if (call("flash_gpu_commands", scratch)) {
					var memory:ByteArray = CModule.ram;
					memory.position = scratch;
					var address:int = memory.readInt();
					gpu.execute(memory, address, memory.readInt());
					return true;
				}
				return false;
			}
			if (!call("flash_framebuffer", scratch)) {
				return false;
			}
			var ram:ByteArray = CModule.ram;
			ram.position = scratch;
			var pixels:int = ram.readInt();
			var w:int = ram.readInt();
			var h:int = ram.readInt();
			var pitch:int = ram.readInt();
			if (pitch != w * 4) {
				return false;
			}
			if (w != screen.width || h != screen.height) {
				screen.dispose();
				screen = new BitmapData(w, h, false, 0);
				view.bitmapData = screen;
				view.width = WIDTH;
				view.height = HEIGHT;
			}
			ram.position = pixels;
			screen.setPixels(screen.rect, ram);
			return true;
		}

		private function storeSaves():void {
			var changed:Boolean = false;
			var pointer:int;
			while ((pointer = call("flash_dirty_path")) != 0) {
				var path:String = CModule.readString(pointer, cstringLength(pointer));
				var handle:Object = CModule.vfs.getFileHandleFromPath(path);
				if (path.indexOf("/isle/save/") == 0 && handle && handle.bytes) {
					if (!save.data.files) {
						save.data.files = {};
					}
					var copy:ByteArray = new ByteArray();
					copy.writeBytes(handle.bytes);
					save.data.files[path] = copy;
					changed = true;
				}
			}
			if (changed) {
				try {
					save.flush();
				}
				catch (error:Error) {
					trace("ISLE could not save: " + error);
				}
			}
		}

		private function cstringLength(pointer:int):int {
			var ram:ByteArray = CModule.ram;
			ram.position = pointer;
			var n:int = 0;
			while (ram.readByte() != 0) {
				n++;
			}
			return n;
		}

		private function onSample(e:SampleDataEvent):void {
			var wanted:int = 2048;
			var produced:int = 0;
			try {
				var samples:int = call("flash_audio", wanted, scratch);
				var ram:ByteArray = CModule.ram;
				ram.position = scratch;
				produced = ram.readInt();
				ram.position = samples;
				for (var i:int = 0; i < produced * 2; i++) {
					e.data.writeFloat(ram.readFloat());
				}
			}
			catch (error:*) {
				trace("ISLE audio stopped: " + describe(error));
				return;
			}
			// Pad with silence: a short block would end the sound.
			for (var j:int = produced * 2; j < wanted * 2; j++) {
				e.data.writeFloat(0);
			}
		}

		private function clamp(v:Number, max:int):int {
			return v < 0 ? 0 : v >= max ? max - 1 : int(v);
		}

		private function onMouseMove(e:MouseEvent):void {
			// The game expects window coordinates.
			var area:Rectangle = gpu ? gpu.bounds : new Rectangle(0, 0, WIDTH, HEIGHT);
			var w:int = gpu ? WIDTH : screen.width;
			var h:int = gpu ? HEIGHT : screen.height;
			var x:int = clamp((mouseX - area.x) * w / area.width, w);
			var y:int = clamp((mouseY - area.y) * h / area.height, h);
			call("flash_mouse_motion", x, y, x - lastX, y - lastY, buttons);
			lastX = x;
			lastY = y;
		}

		private function onMouseDown(e:MouseEvent):void {
			onMouseMove(e);
			buttons = 1;
			call("flash_mouse_button", lastX, lastY, 1, 1);
		}

		private function onMouseUp(e:MouseEvent):void {
			onMouseMove(e);
			buttons = 0;
			call("flash_mouse_button", lastX, lastY, 1, 0);
		}

		// Flash key code to SDL [keycode, scancode].
		private function onKey(e:KeyboardEvent):void {
			var code:int = e.keyCode;
			var key:int = 0;
			var scan:int = 0;
			if (code >= 65 && code <= 90) {
				key = code + 32;
				scan = code - 65 + 4;
			}
			else if (code >= 48 && code <= 57) {
				key = code;
				scan = code == 48 ? 39 : code - 49 + 30;
			}
			else if (code >= 112 && code <= 123) {
				scan = code - 112 + 58;
				key = 0x40000000 | scan;
			}
			else {
				switch (code) {
					case 13: key = 13; scan = 40; break;
					case 27: key = 27; scan = 41; break;
					case 8: key = 8; scan = 42; break;
					case 9: key = 9; scan = 43; break;
					case 32: key = 32; scan = 44; break;
					case 39: scan = 79; break;
					case 37: scan = 80; break;
					case 40: scan = 81; break;
					case 38: scan = 82; break;
					case 17: scan = 224; break;
					case 16: scan = 225; break;
					case 19: scan = 72; break;
					default: return;
				}
				if (!key) {
					key = 0x40000000 | scan;
				}
			}
			call("flash_key", key, scan, e.type == KeyboardEvent.KEY_DOWN ? 1 : 0, 0);
		}
	}
}
