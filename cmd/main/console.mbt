///|
// Each command emits just one report. Keep a bounded queue of UTF-8
// writes, waiting for drain before starting another chunk. Never split a
// surrogate pair. A pipe error overrides even a previously selected 3/4.
extern "js" fn print_report(message : String, published : Bool) -> Unit =
  #| (message,published) => {
  #|   const out = process.stdout;
  #|   const text = message + '\n';
  #|   let at = 0, stopped = false;
  #|   function fail(e) {
  #|     if (stopped) return;
  #|     stopped = true;
  #|     process.exitCode = 2;
  #|     process.stderr.on('error', () => {});
  #|     const note = published ? '; CSV already published' : '';
  #|     process.stderr.write('stdout: ' + (e.code || e.message) + '; report delivery failed' + note + '\n');
  #|   }
  #|   function pump() {
  #|     try {
  #|       while (!stopped && at < text.length) {
  #|         let end = Math.min(at + 16384, text.length);
  #|         const c = text.charCodeAt(end-1);
  #|         if (c >= 0xd800 && c <= 0xdbff) end--;
  #|         const part = text.slice(at, end);
  #|         at = end;
  #|         if (!out.write(part)) {
  #|           out.once('drain', pump);
  #|           return;
  #|         }
  #|       }
  #|     } catch(e) { fail(e); }
  #|   }
  #|   out.on('error', fail);
  #|   out.once('close', () => { if (at < text.length) fail(Error('stream closed')); });
  #|   pump();
  #| }

///|
extern "js" fn print_error(message : String) -> Unit =
  #| message => {
  #|   process.stderr.on('error', () => { process.exitCode = 2; });
  #|   process.stderr.write(message + '\n');
  #| }

///|
extern "js" fn set_exit_code(code : Int32) -> Unit = "(code) => { process.exitCode = code; }"
