// CSV state machine adapted from huahai29/moonplacement (MIT).

///|
#derive(Eq)
priv enum CsvState {
  Start
  Bare
  Quoted
  Closed
}

///|
priv struct CsvRow {
  line : Int32
  width : Int32
  fields : Array[String]
}

///|
// Adapt the original string entry points to the same pull parser.
fn single_chunk(input : String) -> () -> String? raise ClockError {
  let mut ready = true
  () => {
    if ready {
      ready = false
      Some(input)
    } else {
      None
    }
  }
}

///|
// Keep the incomplete field, its row and a projection mask. Callback errors
// stop the producer immediately. An empty chunk is data, never EOF.
fn scan_csv(
  next : () -> String? raise ClockError,
  source : String,
  keep : Array[String],
  emit : (CsvRow) -> Unit raise ClockError,
  large~ : Bool = false,
) -> Unit raise ClockError {
  let mut fields : Array[String] = []
  let cell = StringBuilder()
  let mut mask : Array[Bool] = []
  let mut column = 0
  let mut selected = true
  let mut state = Start
  let mut line = 1
  let mut row_line = 1
  let mut after_cr = false
  let mut units = 0
  let mut rows = 0
  let max_rows = if large { 1_000_000 } else { 100_000 }
  let max_units = if large { 134_217_728 } else { 8_388_608 }
  let mut nonblank = false
  while true {
    let chunk = next()
    // A synthetic newline flushes the last unterminated record without
    // treating a CR at a chunk boundary as a second newline.
    if chunk is None && state == Quoted {
      raise InvalidInput(source, "Unclosed quote from line \{row_line}")
    }
    let input = chunk.unwrap_or("\n")
    if chunk is Some(_) && input.length() > max_units - units {
      raise InvalidInput(source, "CSV exceeds \{max_units} code units")
    }
    for index, ch in input.iter2() {
      if units == 0 && index == 0 && ch == '\u{FEFF}' {
        continue
      }
      if after_cr {
        after_cr = false
        if ch == '\n' {
          continue
        }
      }
      match ch {
        '\r' | '\n' => {
          if state == Quoted {
            if selected {
              cell.write_char('\n')
            }
          } else {
            if column != 0 || state == Closed || nonblank {
              if rows > max_rows {
                raise InvalidInput(source, "CSV exceeds \{max_rows} data rows")
              }
              if selected {
                fields.push(cell.to_string())
              }
              emit({ line: row_line, width: column + 1, fields, })
              if rows == 0 && !keep.is_empty() {
                mask = fields.map(field => {
                  keep.contains(field.trim().to_owned())
                })
              }
              rows += 1
              fields = []
            }
            cell.reset()
            nonblank = false
            column = 0
            selected = mask.is_empty() || mask[0]
            state = Start
            row_line = line + 1
          }
          line += 1
          after_cr = ch == '\r'
        }
        ',' if state != Quoted => {
          if selected {
            fields.push(cell.to_string())
          }
          column += 1
          if column >= 256 {
            raise InvalidInput(source, "Line \{row_line} exceeds 256 columns")
          }
          cell.reset()
          selected = mask.is_empty() || (column < mask.length() && mask[column])
          state = Start
        }
        '"' =>
          match state {
            Start => state = Quoted
            Quoted => state = Closed
            Closed => {
              if selected {
                cell.write_char('"')
              }
              state = Quoted
            }
            Bare =>
              raise InvalidInput(source, "Unexpected quote on line \{line}")
          }
        _ => {
          if state == Closed {
            raise InvalidInput(
              source,
              "Expected comma or newline after quote on line \{line}",
            )
          }
          if selected {
            cell.write_char(ch)
          }
          if !nonblank && column == 0 && ch != ' ' && ch != '\t' {
            nonblank = true
          }
          if state == Start {
            state = Bare
          }
        }
      }
    }
    if chunk is None {
      break
    }
    units += input.length()
  }
}

///|
// Validate even columns the consumer ignores. Resolve a typed projection
// once, including for a valid header that is followed by no records.
fn[Schema] read_csv_rows(
  next : () -> String? raise ClockError,
  source : String,
  keep : Array[String],
  header : (Map[String, Int32]) -> Schema raise ClockError,
  consume : (Schema, Array[String], String) -> Unit raise ClockError,
  record_lines? : Array[Int32],
  large~ : Bool = false,
) -> Unit raise ClockError {
  let mut layout : Schema? = None
  let mut width = 0
  scan_csv(
    next,
    source,
    keep,
    row => {
      match layout {
        None => {
          let columns : Map[String, Int32] = Map([])
          let names : Map[String, Bool] = Map([])
          for field in row.fields {
            let name = field.trim().to_owned()
            guard !name.is_empty() && !names.contains(name) else {
              raise InvalidInput(
                source,
                "Empty or duplicate CSV header: \{name}",
              )
            }
            names.set(name, true)
            if keep.contains(name) {
              columns.set(name, columns.length())
            }
          }
          width = row.width
          layout = Some(header(columns))
        }
        Some(schema) => {
          let here = "\{source} line \{row.line}"
          guard row.width == width else {
            raise InvalidInput(here, "Wrong number of CSV fields")
          }
          consume(schema, row.fields, here)
          if record_lines is Some(lines) {
            lines.push(row.line)
          }
        }
      }
    },
    large~,
  )
  guard layout is Some(_) else {
    raise InvalidInput(source, "Missing CSV header")
  }
}

///|
fn read_timestamp(
  value : String,
  source : String,
  field~ : String = "device_time_s",
) -> Double raise ClockError {
  let time_s = @string.parse_double(value.trim()) catch {
    _ => raise InvalidInput(source, "Invalid \{field}")
  }
  guard time_s.is_finite() else {
    raise InvalidInput(source, "\{field} must be finite")
  }
  if time_s == 0.0 && nonzero_mantissa(value.trim()) {
    raise InvalidInput(source, "Nonzero \{field} underflowed to zero")
  }
  time_s
}

///|
// Exponent digits in a true zero, such as -0.00e-12, are insignificant.
fn nonzero_mantissa(value : StringView) -> Bool {
  for c in value {
    if c == 'e' || c == 'E' {
      break
    }
    if c >= '1' && c <= '9' {
      return true
    }
  }
  false
}
