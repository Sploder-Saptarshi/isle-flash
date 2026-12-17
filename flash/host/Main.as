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

	[SWF(width="640", height="480", frameRate="60", backgroundColor="#000000")]
	public class Main extends Sprite {
		private static const WIDTH:int = 640;
		private static const HEIGHT:int = 480;

		private var status:TextField;
		private var screen:BitmapData = new BitmapData(WIDTH, HEIGHT, false, 0);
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
		private var since:int = 0;
		private var sound:Sound;

		public function Main() {
			if (stage) {
				start();
			}
			else {
				addEventListener(Event.ADDED_TO_STAGE, start);
			}
		}

		private function start(e:Event = null):void {
			stage.scaleMode = StageScaleMode.SHOW_ALL;
			stage.align = "";

			addChild(new Bitmap(screen, "auto", true));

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

			var list:URLLoader = loader("gamedata.txt", URLLoaderDataFormat.TEXT);
			list.addEventListener(Event.COMPLETE, onList);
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
			addDirectory("/isle");
			addDirectory("/isle/data");
			addDirectory("/isle/save");
			loadNext();
		}

		private function loadNext():void {
			if (fileIndex == files.length) {
				say("Starting...");
				addEventListener(Event.ENTER_FRAME, boot);
				return;
			}
			var entry:Object = files[fileIndex];
			var l:URLLoader = loader("gamedata/" + escapePath(entry.path), URLLoaderDataFormat.BINARY);
			l.addEventListener(ProgressEvent.PROGRESS, function(p:ProgressEvent):void {
				progress(bytesDone + p.bytesLoaded);
			});
			l.addEventListener(Event.COMPLETE, function(done:Event):void {
				addFile("/isle/data/" + String(entry.path).toLowerCase(), ByteArray(l.data));
				bytesDone += entry.size;
				progress(bytesDone);
				fileIndex++;
				loadNext();
			});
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
				addFile(path, stored[path]);
			}
			if (!CModule.vfs.getFileHandleFromPath("/isle/save/isle.ini")) {
				var ini:ByteArray = new ByteArray();
				ini.writeUTFBytes("[isle]\n" +
					"diskpath = /isle/data\n" +
					"cdpath = /isle/data\n" +
					"mediapath = /isle/data\n" +
					"savepath = /isle/save\n" +
					"Full Screen = false\n" +
					"Exclusive Full Screen = false\n" +
					"3DSound = true\n" +
					"Music = true\n");
				addFile("/isle/save/isle.ini", ini);
			}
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
				present();
				storeSaves();
			}
			catch (error:*) {
				fail("The game crashed: " + describe(error));
				return;
			}
			var now:int = getTimer();
			busy += now - began;
			if (++frames % 150 == 0) {
				trace("ISLE frame " + frames + ": " + Math.round(150000 / (now - since)) + " fps, " +
					(busy / 150).toFixed(1) + "ms per frame");
				since = now;
				busy = 0;
			}
		}

		private function present():void {
			if (!call("flash_framebuffer", scratch)) {
				return;
			}
			var ram:ByteArray = CModule.ram;
			ram.position = scratch;
			var pixels:int = ram.readInt();
			var w:int = ram.readInt();
			var h:int = ram.readInt();
			var pitch:int = ram.readInt();
			if (w != WIDTH || h != HEIGHT || pitch != WIDTH * 4) {
				return;
			}
			ram.position = pixels;
			screen.setPixels(screen.rect, ram);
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
			var x:int = clamp(mouseX, WIDTH);
			var y:int = clamp(mouseY, HEIGHT);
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
