package {
	import flash.utils.ByteArray;
	import flash.utils.Endian;

	// Just enough of an AGAL assembler for the game's shaders: one instruction
	// per line, "op dest, source[, source]".
	public class Agal {
		private static const OPCODES:Object = {
			mov: 0x00, add: 0x01, sub: 0x02, mul: 0x03, max: 0x07, pow: 0x0b, nrm: 0x0e, dp3: 0x12, dp4: 0x13,
			sat: 0x16, m33: 0x17, m44: 0x18, tex: 0x28, slt: 0x2a
		};

		public static function assemble(vertex:Boolean, lines:Array):ByteArray {
			var out:ByteArray = new ByteArray();
			out.endian = Endian.LITTLE_ENDIAN;
			out.writeByte(0xa0);
			out.writeUnsignedInt(1);
			out.writeByte(0xa1);
			out.writeByte(vertex ? 0 : 1);
			for each (var line:String in lines) {
				var parts:Array = line.split(/[\s,]+/);
				var op:String = parts.shift();
				out.writeUnsignedInt(OPCODES[op]);
				destination(out, parts.shift(), vertex);
				source(out, parts[0], vertex);
				if (op == "tex") {
					sampler(out, parts[1], parts[2]);
				}
				else if (parts.length > 1) {
					source(out, parts[1], vertex);
				}
				else {
					out.writeUnsignedInt(0);
					out.writeUnsignedInt(0);
				}
			}
			return out;
		}

		// Splits "vt2.xyz" into register type, number and component list.
		private static function register(text:String, vertex:Boolean):Object {
			var match:Array = /^(va|vc|vt|op|v|fc|ft|fs|oc)(\d*)(?:\.([xyzw]+))?$/.exec(text);
			var types:Object = {va: 0, vc: 1, vt: 2, op: 3, v: 4, fc: 1, ft: 2, fs: 5, oc: 3};
			return {type: types[match[1]], number: int(match[2]), parts: match[3] || ""};
		}

		private static function destination(out:ByteArray, text:String, vertex:Boolean):void {
			var r:Object = register(text, vertex);
			var mask:int = 0;
			for each (var c:String in (r.parts || "xyzw").split("")) {
				mask |= 1 << "xyzw".indexOf(c);
			}
			out.writeShort(r.number);
			out.writeByte(mask);
			out.writeByte(r.type);
		}

		private static function source(out:ByteArray, text:String, vertex:Boolean):void {
			var r:Object = register(text, vertex);
			var swizzle:int = 0;
			var parts:String = r.parts || "xyzw";
			for (var i:int = 0; i < 4; i++) {
				swizzle |= "xyzw".indexOf(parts.charAt(Math.min(i, parts.length - 1))) << (i * 2);
			}
			out.writeShort(r.number);
			out.writeByte(0);
			out.writeByte(swizzle);
			out.writeByte(r.type);
			out.writeByte(0);
			out.writeByte(0);
			out.writeByte(0);
		}

		// flags: "repeat" (linear), "clamp" (linear) or "nearest" (clamped), no mipmaps.
		private static function sampler(out:ByteArray, text:String, flags:String):void {
			var bits:uint = 5;
			if (flags == "repeat") {
				bits |= 1 << 20;
			}
			if (flags != "nearest") {
				bits |= 1 << 28;
			}
			out.writeShort(register(text, false).number);
			out.writeByte(0);
			out.writeByte(0);
			out.writeUnsignedInt(bits);
		}
	}
}
