///|
// Decode in bounded chunks. A split UTF-8 sequence is completed by the
// next read, or rejected on the last flush. Never reopen by path mid-read.
priv type Input

///|
extern "js" fn open_input(path : String, limit_mib : Int32) -> Input =
  #| (path, limitMib) => {
  #|   const fs = process.getBuiltinModule('node:fs');
  #|   const opts = {bigint:true};
  #|   const limit = limitMib * 1024 * 1024;
  #|   const overflow = () => new Error('input exceeds ' + limitMib + ' MiB');
  #|   const src = { path, limit, overflow, size:0 };
  #|   try {
  #|     const a = fs.lstatSync(path, opts);
  #|     if (!a.isFile()) throw Error('expected a regular file, not a symbolic link');
  #|     const {O_RDONLY,O_NONBLOCK,O_NOFOLLOW} = fs.constants;
  #|     src.fd = fs.openSync(path, O_RDONLY | (O_NONBLOCK ?? 0) | (O_NOFOLLOW ?? 0));
  #|     const check = b => {
  #|       if (!b.isFile() || b.dev !== a.dev || b.ino !== a.ino || b.size !== a.size ||
  #|           b.mtimeNs !== a.mtimeNs || b.ctimeNs !== a.ctimeNs) throw Error('input changed during read');
  #|     };
  #|     src.verify = () => {
  #|       check(fs.fstatSync(src.fd, opts));
  #|       check(fs.lstatSync(path, opts));
  #|     };
  #|     src.verify();
  #|     if (a.size > limit) throw overflow();
  #|     src.length = Number(a.size);
  #|     src.bytes = Buffer.allocUnsafe(Math.min(65536, src.length + 1));
  #|     src.decoder = new TextDecoder('utf-8', {fatal:true});
  #|   } catch (e) { src.error = (e.message || e.code || 'I/O failure'); }
  #|   return src;
  #| }

///|
extern "js" fn Input::read(self : Input) -> String =
  #| src => {
  #|   try {
  #|     if (src.error) return 'E' + src.error;
  #|     if (src.done) return '';
  #|     const fs = process.getBuiltinModule('node:fs');
  #|     const count = fs.readSync(src.fd, src.bytes, 0,
  #|       Math.min(src.bytes.length, src.limit + 1 - src.size), null);
  #|     if (!count) {
  #|       src.verify();
  #|       if (src.size !== src.length) throw Error('incomplete input');
  #|       src.done = true;
  #|       const tail = src.decoder.decode();
  #|       return tail ? 'T' + tail : '';
  #|     }
  #|     src.size += count;
  #|     if (src.size > src.limit) throw src.overflow();
  #|     return 'T' + src.decoder.decode(src.bytes.subarray(0,count), {stream:true});
  #|   } catch (e) { return 'E' + (e.message || e.code || 'I/O failure'); }
  #| }

///|
extern "js" fn Input::close(self : Input) -> String =
  #| src => {
  #|   try {
  #|     if (src.fd !== undefined) {
  #|       const fd = src.fd;
  #|       src.fd = undefined;
  #|       process.getBuiltinModule('node:fs').closeSync(fd);
  #|     }
  #|     return '';
  #|   } catch (e) { return e.message || e.code || 'I/O failure'; }
  #| }

///|
fn[T] read_chunks(
  path : String,
  parse : (() -> String? raise @clock.ClockError) -> T raise @clock.ClockError,
  limit_mib~ : Int32 = 8,
) -> T raise @clock.ClockError {
  let input = open_input(path, limit_mib)
  errdefer ignore(input.close())
  let parsed = parse(() => {
    let chunk = input.read()
    if chunk.is_empty() {
      return None
    }
    guard chunk.strip_prefix("T") is Some(text) else {
      raise @clock.InvalidInput(path, chunk[1:].to_owned())
    }
    Some(text.to_owned())
  })
  let error = input.close()
  guard error.is_empty() else { raise @clock.InvalidInput(path, error) }
  parsed
}

///|
fn read_text(
  path : String,
  limit_mib~ : Int32 = 8,
) -> String raise @clock.ClockError {
  read_chunks(
    path,
    next => {
      let contents = StringBuilder()
      while next() is Some(chunk) {
        contents.write_string(chunk)
      }
      contents.to_string()
    },
    limit_mib~,
  )
}

///|
fn load(
  path : String,
  require_pulse_id~ : Bool = true,
) -> Array[@clock.Event] raise @clock.ClockError {
  read_chunks(path, next => {
    @clock.read_log_chunks(next, source=path, require_pulse_id~)
  })
}

///|
fn load_sessions(path : String) -> @clock.SessionLog raise @clock.ClockError {
  read_chunks(path, next => @clock.read_session_log_chunks(next, source=path))
}

///|
fn load_edges(path : String) -> @clock.EdgeTrace raise @clock.ClockError {
  read_chunks(path, next => @clock.read_edge_log_chunks(next, source=path))
}

///|
fn load_anchors(
  path : String,
) -> Array[@clock.PulseAnchor] raise @clock.ClockError {
  read_chunks(path, next => @clock.read_pulse_anchors_chunks(next, source=path))
}
