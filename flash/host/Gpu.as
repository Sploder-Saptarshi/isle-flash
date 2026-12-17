package {
	import flash.display.BitmapData;
	import flash.display.Stage;
	import flash.display.Stage3D;
	import flash.display3D.Context3D;
	import flash.display3D.Context3DBlendFactor;
	import flash.display3D.Context3DClearMask;
	import flash.display3D.Context3DCompareMode;
	import flash.display3D.Context3DProgramType;
	import flash.display3D.Context3DTextureFormat;
	import flash.display3D.Context3DTriangleFace;
	import flash.display3D.Context3DVertexBufferFormat;
	import flash.display3D.IndexBuffer3D;
	import flash.display3D.Program3D;
	import flash.display3D.VertexBuffer3D;
	import flash.display3D.textures.Texture;
	import flash.events.ErrorEvent;
	import flash.events.Event;
	import flash.geom.Matrix;
	import flash.geom.Rectangle;
	import flash.utils.ByteArray;
	import flash.utils.Endian;

	// Replays the command stream of miniwin's Flash renderer on Stage3D.
	public class Gpu {
		private static const WIDTH:int = 640;
		private static const HEIGHT:int = 480;
		// Render targets must have power-of-two sizes; the picture uses a part.
		private static const TARGET_WIDTH:int = 1024;
		private static const TARGET_HEIGHT:int = 512;
		// Stage3D allows 4096 buffers of each kind.
		private static const MAX_MESHES:int = 3000;

		private var stage:Stage;
		private var stage3D:Stage3D;
		private var context:Context3D;
		private var ready:Function;

		private var textured:Program3D;
		private var plain:Program3D;
		private var flat:Program3D;
		private var quad:VertexBuffer3D;
		private var quadIndices:IndexBuffer3D;
		private var white:Texture;
		// The picture persists between frames in one of two render targets, as
		// the game only redraws what changed on its 2D screens.
		private var targets:Array;
		private var current:int = 0;
		private var needsSetup:Boolean = true;
		private var blending:Boolean = false;
		private var program:Program3D;

		// Source data is kept so that GPU objects can be recreated.
		private var textureData:Object = {};
		private var textures:Object = {};
		private var meshData:Object = {};
		private var meshes:Object = {};
		private var meshCount:int = 0;
		private var clock:int = 0;

		// Calls ready(true) once there is a hardware context, ready(false) if
		// there is none.
		public function Gpu(stage:Stage, ready:Function) {
			this.stage = stage;
			this.ready = ready;
			stage3D = stage.stage3Ds[0];
			stage3D.addEventListener(Event.CONTEXT3D_CREATE, created);
			stage3D.addEventListener(ErrorEvent.ERROR, function(e:ErrorEvent):void {
				trace("ISLE no Stage3D: " + e.text);
				report(false);
			});
			stage3D.requestContext3D("auto");
		}

		private function report(available:Boolean):void {
			if (ready != null) {
				var callback:Function = ready;
				ready = null;
				callback(available);
			}
		}

		// Also runs again after the device is lost, with a fresh context.
		private function created(e:Event):void {
			context = stage3D.context3D;
			if (context.driverInfo.indexOf("Software") >= 0) {
				trace("ISLE Stage3D is software only: " + context.driverInfo);
				report(false);
				return;
			}
			trace("ISLE Stage3D " + context.driverInfo);
			textures = {};
			meshes = {};
			meshCount = 0;
			needsSetup = true;
			resize();

			var lights:Array = [];
			for (var i:int = 0; i < 3; i++) {
				// Diffuse term into vt2, specular term into vt3.
				lights.push(
					"mul vt4.xyz, vt6.xyz, vc" + (8 + i * 2) + ".w",
					"sub vt4.xyz, vc" + (8 + i * 2) + ".xyz, vt4.xyz",
					"nrm vt4.xyz, vt4.xyz",
					"dp3 vt1.x, vt0.xyz, vt4.xyz",
					// No highlight on faces turned away from the light.
					"slt vt1.z, vc18.y, vt1.x",
					"max vt1.x, vt1.x, vc18.y",
					"mul vt4.xyz, vc" + (9 + i * 2) + ", vt1.x",
					"add vt2.xyz, vt2.xyz, vt4.xyz",
					"dp3 vt1.y, vt0, vc" + (15 + i),
					"max vt1.y, vt1.y, vc18.w",
					"pow vt1.y, vt1.y, vc18.x",
					"mul vt1.y, vt1.y, vt1.z",
					"mul vt4.xyz, vc" + (9 + i * 2) + ", vt1.y",
					"add vt3.xyz, vt3.xyz, vt4.xyz"
				);
			}
			var vertex:ByteArray = Agal.assemble(true, [
				"m44 vt5, va0, vc0",
				// The picture only covers part of the render target.
				"mul vt1.x, vt5.w, vc22.z",
				"mul vt1.y, vt5.w, vc22.w",
				"mul vt5.xy, vt5, vc22",
				"add vt5.xy, vt5.xy, vt1.xy",
				"mov op, vt5",
				"dp4 vt6.x, va0, vc19",
				"dp4 vt6.y, va0, vc20",
				"dp4 vt6.z, va0, vc21",
				"m33 vt0.xyz, va1, vc4",
				"nrm vt0.xyz, vt0.xyz",
				"mov vt0.w, vc18.y",
				"mov vt2, vc14",
				"mov vt3, vc18.y"
			].concat(lights, [
				"mul vt2.xyz, vt2, vc7",
				"sat vt2.xyz, vt2",
				"mov vt2.w, vc7.w",
				"mov v0, vt2",
				"mul vt3.xyz, vt3, vc18.z",
				"sat vt3.xyz, vt3",
				"mov v1, va2",
				"mov v2, vt3"
			]));
			textured = upload(vertex, [
				"tex ft0, v1, fs0, repeat",
				"mul ft0.xyz, ft0, v0",
				"add ft0.xyz, ft0, v2",
				"mov oc, ft0"
			]);
			plain = upload(vertex, [
				"mov ft0, v0",
				"add ft0.xyz, ft0, v2",
				"mov oc, ft0"
			]);
			flat = upload(Agal.assemble(true, [
				"mul vt0, va0, vc0.zwzw",
				"add vt0.xy, vt0, vc0",
				"mov vt0.zw, vc2.zw",
				"mov op, vt0",
				"mul vt1, va0, vc1.zwzw",
				"add vt1.xy, vt1, vc1",
				"mov v0, vt1"
			]), [
				"tex ft0, v0, fs0, nearest",
				"mul ft0, ft0, fc1",
				"mov oc, ft0"
			]);

			quad = context.createVertexBuffer(4, 2);
			quad.uploadFromVector(new <Number>[0, 0, 1, 0, 1, 1, 0, 1], 0, 4);
			quadIndices = context.createIndexBuffer(6);
			quadIndices.uploadFromVector(new <uint>[0, 1, 2, 0, 2, 3], 0, 6);

			white = context.createTexture(1, 1, Context3DTextureFormat.BGRA, false);
			var pixel:ByteArray = new ByteArray();
			pixel.writeUnsignedInt(0xffffffff);
			white.uploadFromByteArray(pixel, 0);

			targets = [
				context.createTexture(TARGET_WIDTH, TARGET_HEIGHT, Context3DTextureFormat.BGRA, true),
				context.createTexture(TARGET_WIDTH, TARGET_HEIGHT, Context3DTextureFormat.BGRA, true)
			];
			report(true);
		}

		private function upload(vertex:ByteArray, fragment:Array):Program3D {
			var result:Program3D = context.createProgram();
			result.upload(vertex, Agal.assemble(false, fragment));
			return result;
		}

		// Where the picture is on the stage, letterboxed.
		public function get bounds():Rectangle {
			var scale:Number = Math.min(stage.stageWidth / WIDTH, stage.stageHeight / HEIGHT);
			var w:int = WIDTH * scale;
			var h:int = HEIGHT * scale;
			return new Rectangle(int((stage.stageWidth - w) / 2), int((stage.stageHeight - h) / 2), w, h);
		}

		public function resize():void {
			if (context) {
				var area:Rectangle = bounds;
				stage3D.x = area.x;
				stage3D.y = area.y;
				context.configureBackBuffer(Math.max(50, area.width), Math.max(50, area.height), 0, false);
			}
		}

		// Executes count words of commands found at address in memory.
		public function execute(memory:ByteArray, address:int, count:int):void {
			if (!context || context.driverInfo == "Disposed") {
				return;
			}
			var end:int = address + count * 4;
			var at:int = address;
			while (at < end) {
				memory.position = at;
				var op:int = memory.readInt();
				at += 4;
				switch (op) {
					case 1: at = loadTexture(memory); break;
					case 2: at = loadMesh(memory); break;
					case 3: clearColor(memory); at += 12; break;
					case 4: begin3D(); break;
					case 5: draw(memory, at); at += 8 + 88 * 4; break;
					case 6: blend(); break;
					case 7: image(memory); at += 52; break;
					case 8: freeTexture(id(memory, at)); delete textureData[id(memory, at)]; at += 4; break;
					case 9: freeMesh(id(memory, at)); delete meshData[id(memory, at)]; at += 4; break;
					case 10: present(); break;
					default: throw new Error("bad GPU command " + op);
				}
			}
		}

		private function id(memory:ByteArray, at:int):int {
			memory.position = at;
			return memory.readInt();
		}

		private function copy(memory:ByteArray, length:int):ByteArray {
			var data:ByteArray = new ByteArray();
			data.endian = Endian.LITTLE_ENDIAN;
			memory.readBytes(data, 0, length);
			return data;
		}

		private function loadTexture(memory:ByteArray):int {
			var key:int = memory.readInt();
			var w:int = memory.readInt();
			var h:int = memory.readInt();
			var old:Object = textureData[key];
			var pixels:ByteArray = copy(memory, w * h * 4);
			// Video frames change every time: reuse the texture if it fits.
			if (textures[key] && old.width == w && old.height == h) {
				textures[key].uploadFromByteArray(pixels, 0);
			}
			else {
				freeTexture(key);
			}
			textureData[key] = {width: w, height: h, pixels: pixels};
			return memory.position;
		}

		private function texture(key:int):Texture {
			var result:Texture = textures[key];
			if (!result) {
				var data:Object = textureData[key];
				if (!data) {
					return white;
				}
				result = context.createTexture(data.width, data.height, Context3DTextureFormat.BGRA, false);
				result.uploadFromByteArray(data.pixels, 0);
				textures[key] = result;
			}
			return result;
		}

		private function freeTexture(key:int):void {
			if (textures[key]) {
				textures[key].dispose();
				delete textures[key];
			}
		}

		private function loadMesh(memory:ByteArray):int {
			var key:int = memory.readInt();
			var vertices:int = memory.readInt();
			var indices:int = memory.readInt();
			freeMesh(key);
			var data:Object = {vertexCount: vertices, indexCount: indices};
			data.vertices = copy(memory, vertices * 32);
			data.indices = copy(memory, (indices * 2 + 3) & ~3);
			meshData[key] = data;
			return memory.position;
		}

		private function mesh(key:int):Object {
			var result:Object = meshes[key];
			if (!result) {
				var data:Object = meshData[key];
				if (!data || data.vertexCount == 0 || data.indexCount < 3) {
					return null;
				}
				if (meshCount >= MAX_MESHES) {
					evict();
				}
				result = {
					vertices: context.createVertexBuffer(data.vertexCount, 8),
					indices: context.createIndexBuffer(data.indexCount)
				};
				result.vertices.uploadFromByteArray(data.vertices, 0, 0, data.vertexCount);
				result.indices.uploadFromByteArray(data.indices, 0, 0, data.indexCount);
				meshes[key] = result;
				meshCount++;
			}
			result.used = clock;
			return result;
		}

		// Drops the meshes that have not been drawn for a while.
		private function evict():void {
			var stale:Array = [];
			for (var key:String in meshes) {
				if (meshes[key].used < clock - 1) {
					stale.push(int(key));
				}
			}
			for each (var old:int in stale) {
				freeMesh(old);
			}
		}

		private function freeMesh(key:int):void {
			if (meshes[key]) {
				meshes[key].vertices.dispose();
				meshes[key].indices.dispose();
				delete meshes[key];
				meshCount--;
			}
		}

		// Binds the render target and carries the previous picture over, unless
		// the first thing drawn replaces it anyway.
		private function setup(keep:Boolean):void {
			if (!needsSetup) {
				return;
			}
			needsSetup = false;
			context.setRenderToTexture(targets[current], true);
			context.clear(0, 0, 0, 1);
			if (keep) {
				context.setScissorRectangle(null);
				drawQuad(targets[1 - current], -1, 1, 2 * WIDTH / TARGET_WIDTH, -2 * HEIGHT / TARGET_HEIGHT,
					0, 0, WIDTH / TARGET_WIDTH, HEIGHT / TARGET_HEIGHT);
			}
		}

		private function clearColor(memory:ByteArray):void {
			var r:Number = memory.readFloat();
			var g:Number = memory.readFloat();
			var b:Number = memory.readFloat();
			setup(false);
			context.clear(r, g, b, 1, 1, 0, Context3DClearMask.COLOR);
		}

		private function begin3D():void {
			setup(true);
			context.setDepthTest(true, Context3DCompareMode.LESS);
			context.clear(0, 0, 0, 1, 1, 0, Context3DClearMask.DEPTH);
			blending = false;
			program = null;
		}

		private function blend():void {
			blending = true;
			program = null;
		}

		// Restores the 3D pipeline after 2D drawing.
		private function bind(next:Program3D):void {
			if (program == next) {
				return;
			}
			if (!program) {
				context.setScissorRectangle(new Rectangle(0, 0, WIDTH, HEIGHT));
				context.setCulling(Context3DTriangleFace.BACK);
				context.setDepthTest(!blending, Context3DCompareMode.LESS);
				if (blending) {
					context.setBlendFactors(Context3DBlendFactor.SOURCE_ALPHA, Context3DBlendFactor.ONE_MINUS_SOURCE_ALPHA);
				}
				else {
					context.setBlendFactors(Context3DBlendFactor.ONE, Context3DBlendFactor.ZERO);
				}
				var sx:Number = WIDTH / TARGET_WIDTH;
				var sy:Number = HEIGHT / TARGET_HEIGHT;
				context.setProgramConstantsFromVector(Context3DProgramType.VERTEX, 22, new <Number>[sx, sy, sx - 1, 1 - sy]);
			}
			program = next;
			context.setProgram(next);
		}

		private function draw(memory:ByteArray, at:int):void {
			memory.position = at;
			var meshKey:int = memory.readInt();
			var textureKey:int = memory.readInt();
			var buffers:Object = mesh(meshKey);
			if (!buffers) {
				return;
			}
			bind(textureKey == -1 ? plain : textured);
			context.setTextureAt(0, textureKey == -1 ? null : texture(textureKey));
			context.setVertexBufferAt(0, buffers.vertices, 0, Context3DVertexBufferFormat.FLOAT_3);
			context.setVertexBufferAt(1, buffers.vertices, 3, Context3DVertexBufferFormat.FLOAT_3);
			context.setVertexBufferAt(2, buffers.vertices, 6, Context3DVertexBufferFormat.FLOAT_2);
			context.setProgramConstantsFromByteArray(Context3DProgramType.VERTEX, 0, 22, memory, at + 8);
			context.drawTriangles(buffers.indices);
		}

		private function image(memory:ByteArray):void {
			var key:int = memory.readInt();
			var x:Number = memory.readFloat();
			var y:Number = memory.readFloat();
			var w:Number = memory.readFloat();
			var h:Number = memory.readFloat();
			var u:Number = memory.readFloat();
			var v:Number = memory.readFloat();
			var uw:Number = memory.readFloat();
			var vh:Number = memory.readFloat();
			var color:Vector.<Number> = new <Number>[memory.readFloat(), memory.readFloat(), memory.readFloat(), memory.readFloat()];
			setup(true);
			drawQuad(key == -1 ? white : texture(key),
				x * 2 / TARGET_WIDTH - 1, 1 - y * 2 / TARGET_HEIGHT, w * 2 / TARGET_WIDTH, -h * 2 / TARGET_HEIGHT,
				u, v, uw, vh, color);
		}

		// Destination in clip space, source in texture coordinates.
		private function drawQuad(source:Texture, x:Number, y:Number, w:Number, h:Number,
				u:Number, v:Number, uw:Number, vh:Number, color:Vector.<Number> = null):void {
			program = null;
			context.setProgram(flat);
			context.setCulling(Context3DTriangleFace.NONE);
			context.setDepthTest(false, Context3DCompareMode.ALWAYS);
			context.setBlendFactors(Context3DBlendFactor.SOURCE_ALPHA, Context3DBlendFactor.ONE_MINUS_SOURCE_ALPHA);
			context.setVertexBufferAt(1, null);
			context.setVertexBufferAt(2, null);
			context.setVertexBufferAt(0, quad, 0, Context3DVertexBufferFormat.FLOAT_2);
			context.setTextureAt(0, source);
			context.setProgramConstantsFromVector(Context3DProgramType.VERTEX, 0,
				new <Number>[x, y, w, h, u, v, uw, vh, 0, 0, 0, 1]);
			if (!color) {
				color = new <Number>[1, 1, 1, 1];
			}
			context.setProgramConstantsFromVector(Context3DProgramType.FRAGMENT, 1, color);
			context.drawTriangles(quadIndices);
		}

		// Writes the picture as it stands to out, 640x480 ARGB.
		public function read(out:ByteArray):void {
			// Rebinding a render target clears it, so finish with this one and
			// let the next setup() copy it over.
			if (!needsSetup) {
				current = 1 - current;
				needsSetup = true;
			}
			var area:Rectangle = bounds;
			var shot:BitmapData = new BitmapData(Math.max(50, area.width), Math.max(50, area.height), false, 0);
			context.setRenderToBackBuffer();
			context.setScissorRectangle(null);
			context.clear(0, 0, 0, 1);
			drawQuad(targets[1 - current], -1, 1, 2, -2, 0, 0, WIDTH / TARGET_WIDTH, HEIGHT / TARGET_HEIGHT);
			context.drawToBitmapData(shot);
			context.setTextureAt(0, null);
			var picture:BitmapData = shot;
			if (shot.width != WIDTH || shot.height != HEIGHT) {
				picture = new BitmapData(WIDTH, HEIGHT, false, 0);
				picture.draw(shot, new Matrix(WIDTH / shot.width, 0, 0, HEIGHT / shot.height));
				shot.dispose();
			}
			out.writeBytes(picture.getPixels(picture.rect));
			picture.dispose();
		}

		private function present():void {
			setup(true);
			context.setRenderToBackBuffer();
			context.setScissorRectangle(null);
			context.clear(0, 0, 0, 1);
			drawQuad(targets[current], -1, 1, 2, -2, 0, 0, WIDTH / TARGET_WIDTH, HEIGHT / TARGET_HEIGHT);
			context.present();
			context.setTextureAt(0, null);
			current = 1 - current;
			needsSetup = true;
			clock++;
		}
	}
}
