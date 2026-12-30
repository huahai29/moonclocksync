///|
// Each command emits just one report. Keep a bounded queue of UTF-8
// writes, waiting for drain before starting another chunk. Never split a
// surrogate pair. A pipe error overrides even a previously selected 3/4.
extern "js" fn print_report(message : String, published : Bool) -> Unit =
  #| (message,published) => {
  #|   const out = process.stdout;
  #|   const text = message + '\n';
  #|   let at = 0, stopped = false, lastPending = false;
  #|   function fail(e) {
  #|     if (stopped) return;
  #|     stopped = true;
  #|     process.exitCode = 2;
  #|     process.stderr.on('error', () => {});
  #|     const note = published ? '; CSV already published' : '';
  #|     process.stderr.write('stdout: ' + (e.code || e.message) + '; report delivery failed' + note + '\n');
  #|   }
  #|   function flushed(error) {
  #|     lastPending = false;
  #|     if (error) fail(error);
  #|   }
  #|   function pump() {
  #|     lastPending = false;
  #|     try {
  #|       while (!stopped && at < text.length) {
  #|         let end = Math.min(at + 16384, text.length);
  #|         const c = text.charCodeAt(end-1);
  #|         if (c >= 0xd800 && c <= 0xdbff) end--;
  #|         const part = text.slice(at, end);
  #|         at = end;
  #|         // A true return means more data can be queued. It does not
  #|         // mean that the final asynchronous write has completed.
  #|         lastPending = at === text.length;
  #|         if (!out.write(part, lastPending ? flushed : undefined)) {
  #|           out.once('drain', pump);
  #|           return;
  #|         }
  #|       }
  #|     } catch(e) { fail(e); }
  #|   }
  #|   out.on('error', fail);
  #|   out.once('close', () => {
  #|     // The final write may still be buffered even when at === text.length.
  #|     if (at < text.length || (lastPending && !out.writableFinished)) fail(Error('stream closed'));
  #|   });
  #|   pump();
  #| }

///|
extern "js" fn print_error(message : String) -> Unit =
  #| message => {
  #|   process.stderr.on('error', () => { process.exitCode = 2; });
  #|   const safe = message.slice(0,4096).replace(/[\x00-\x1f\x7f-\x9f\u2028\u2029\u202a-\u202e\u2066-\u2069]/g,
  #|     c => JSON.stringify(c).slice(1,-1).startsWith('\\') ? JSON.stringify(c).slice(1,-1) :
  #|       '\\u' + c.charCodeAt(0).toString(16).padStart(4,'0'));
  #|   process.stderr.write(safe + (message.length > 4096 ? '…' : '') + '\n');
  #| }

///|
extern "js" fn set_exit_code(code : Int32) -> Unit = "(code) => { process.exitCode = code; }"
