///|
fn report_file(path : String) -> String raise @clock.ClockError {
  guard !path.is_empty() && !path.has_prefix("--") else {
    raise @clock.InvalidInput(
      "--report-out", "Expected a new filename, use ./ for a name beginning with --",
    )
  }
  path
}

///|
// Compare actual parent identities, including Windows short directory names.
// Never place a diagnostic report at the requested (blocked) CSV path.
extern "js" fn distinct_outputs(
  report : CheckedDirectory,
  csv : CheckedDirectory,
) -> String =
  #| (a, b) => {
  #|   if (a.error || b.error) return a.error || b.error;
  #|   if (a.original.dev !== b.original.dev || a.original.ino !== b.original.ino) return '';
  #|   const key = s => process.platform === 'win32' || process.platform === 'darwin'
  #|     ? s.normalize('NFC').toUpperCase() : s;
  #|   return key(a.name) === key(b.name) ? 'CSV and report need distinct paths' : '';
  #| }

///|
// Match stdout including the trailing LF. Do not build a second full-sized
// buffer when converting a large JSON report to UTF-8.
fn report_chunks(text : String) -> Iter[String] {
  let mut pos = 0
  let mut newline = true
  Iter(() => {
    if pos == text.length() {
      if newline {
        newline = false
        return Some("\n")
      }
      return None
    }
    let begin = pos
    pos += (text.length() - pos).min(16384)
    if pos < text.length() && text[pos - 1] >= 0xd800 && text[pos - 1] <= 0xdbff {
      pos -= 1
    }
    Some(text[begin:pos].to_owned())
  })
}

///|
// In two-file mode validate the report destination and open its private
// staging file before producing the timeline. Still use exclusive creation
// on final publication. The receipt depends on the committed CSV.
fn deliver_report(
  path : String?,
  portable : Bool,
  timeline : String?,
  render : () -> (String, Bool) raise @clock.ClockError,
) -> Unit raise @clock.ClockError {
  guard path is Some(output) else {
    let (text, published) = render()
    print_report(text, published)
    return
  }
  let directory = check_directory(output, true, windows_component)
  let (stage, text, published) = if timeline is Some(csv) {
    let reason = distinct_outputs(
      directory,
      check_directory(csv, true, windows_component),
    )
    guard reason.is_empty() else { raise @clock.InvalidInput(output, reason) }
    let stage = begin_stage(directory, true)
    errdefer stage.discard()
    let error = stage.open_error()
    guard error.is_empty() else { raise @clock.InvalidInput(output, error) }
    let (text, published) = render()
    (stage, text, published)
  } else {
    // Inspection must never include its own report's staging directory.
    let (text, published) = render()
    (begin_stage(directory, true), text, published)
  }
  errdefer (if published {
    print_error(
      "CSV already published; report delivery failed. Check both destinations before retrying.",
    )
  })
  ignore(stage.commit(output, report_chunks(text), portable, "Report"))
}
