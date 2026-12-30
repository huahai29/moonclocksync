///|
// Keep the byte cap and identity checks on the same descriptor. The leading
// tag distinguishes host failures from valid UTF-8, including an empty file.
#borrow(allowed)
extern "js" fn snapshot(
  path : String,
  limit : Int32,
  allowed : (String) -> Bool,
) -> String =
  #| (path,limit,allowed) => {
  #|   const fs = process.getBuiltinModule('node:fs'), c = fs.constants;
  #|   try {
  #|     const old = fs.lstatSync(path,{bigint:true});
  #|     if (!old.isFile() || old.size > BigInt(limit)) return 'EInvalid fixture file or size';
  #|     const fd = fs.openSync(path,c.O_RDONLY | (c.O_NONBLOCK ?? 0) | (c.O_NOFOLLOW ?? 0));
  #|     try {
  #|       const verify = () => {
  #|         const st = fs.fstatSync(fd,{bigint:true});
  #|         if (!st.isFile() || st.ino !== old.ino || st.dev !== old.dev ||
  #|             st.size !== old.size || st.mtimeNs !== old.mtimeNs || st.ctimeNs !== old.ctimeNs)
  #|           throw Error('Fixture changed');
  #|       };
  #|       verify();
  #|       const data = Buffer.alloc(Number(old.size));
  #|       for (let n=0; n<data.length;) {
  #|         const count = fs.readSync(fd,data,n,data.length-n,null);
  #|         if (!count) return 'EShort fixture read';
  #|         n += count;
  #|       }
  #|       verify();
  #|       const digest = process.getBuiltinModule('node:crypto').createHash('sha256').update(data).digest('hex');
  #|       if (!allowed(digest)) return 'EUnexpected fixture SHA-256';
  #|       return 'T'+new TextDecoder('utf8',{fatal:true}).decode(data);
  #|     } finally { fs.closeSync(fd); }
  #|   } catch(e) { return 'EFixture read failed: '+(e.code || e.message); }
  #| }

///|
pub fn read(
  path : String,
  digest : String,
  limit~ : Int32 = 2097152,
) -> String raise {
  let text = snapshot(path, limit, hash => digest == hash)
  guard text.strip_prefix("T") is Some(raw) else { fail(text[1:].to_owned()) }
  raw.to_owned()
}

///|
pub fn ibl(folder : String, channel : String) -> String raise {
  let (a, b) = match channel {
    "probe00" =>
      (
        "0d3a1619580180cf9690c0519abb23268bb6055dcdb4f3e70767f56c774f87dd", "bbd426920348f10c3c0d61762e8a9a1b0688b1e673ce557e7d7728de853f08e5",
      )
    "probe01" =>
      (
        "600eaa0e2e63a0fac3838a03a74e2018e3c94caf9f4d953007d65b42fbdb08e9", "631b18600bf871868b934f2de33b59c04a0bce546f1507a8d5142c17006619ac",
      )
    "nidq" =>
      (
        "eace0cd2d63d9f18ead25b75061bc543700850232417fd036ad53acd15417ac4", "867847162d49402381f35e10a2b778ef34b4c94378c9940a4365bc33f190db32",
      )
    _ => fail("Unknown pulse channel")
  }
  let text = snapshot("\{folder}/\{channel}.csv", 131072, hash => {
    hash == a || hash == b
  })
  guard text.strip_prefix("T") is Some(raw) else { fail(text[1:].to_owned()) }
  raw.to_owned()
}
