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
fn csv_row(
  rows : Array[CsvRow],
  fields : Array[String],
  width : Int32,
  blank : Bool,
  line : Int32,
  source : String,
) -> Unit raise ClockError {
  if blank {
    return
  }
  if rows.length() >= 100_001 {
    raise InvalidInput(source, "CSV exceeds 100000 data rows")
  }
  rows.push({ line, width, fields, })
}

///|
fn parse_csv(
  input : String,
  source : String,
  keep~ : Array[String] = [],
) -> Array[CsvRow] raise ClockError {
  if input.length() > 8_388_608 {
    raise InvalidInput(source, "CSV exceeds 8388608 code units")
  }
  let rows : Array[CsvRow] = []
  let mut fields : Array[String] = []
  let cell = StringBuilder()
  let mut mask : Array[Bool] = []
  let mut column = 0
  let mut selected = true
  let mut state = Start
  let mut line = 1
  let mut row_line = 1
  let mut after_cr = false
  for index, ch in input.iter2() {
    if index == 0 && ch == '\u{FEFF}' {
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
          if selected || column == 0 {
            cell.write_char('\n')
          }
        } else {
          let text = if selected || column == 0 { cell.to_string() } else { "" }
          if selected {
            fields.push(text)
          }
          let blank = column == 0 && state != Closed && text.trim().is_empty()
          csv_row(rows, fields, column + 1, blank, row_line, source)
          if mask.is_empty() && rows.length() == 1 && !keep.is_empty() {
            mask = rows[0].fields.map(field => {
              keep.contains(field.trim().to_owned())
            })
          }
          fields = []
          cell.reset()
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
            if selected || column == 0 {
              cell.write_char('"')
            }
            state = Quoted
          }
          Bare => raise InvalidInput(source, "Unexpected quote on line \{line}")
        }
      _ => {
        if state == Closed {
          raise InvalidInput(
            source,
            "Expected comma or newline after quote on line \{line}",
          )
        }
        if selected || column == 0 {
          cell.write_char(ch)
        }
        if state == Start {
          state = Bare
        }
      }
    }
  }
  if state == Quoted {
    raise InvalidInput(source, "Unclosed quote from line \{row_line}")
  }
  let text = if selected || column == 0 { cell.to_string() } else { "" }
  if selected {
    fields.push(text)
  }
  csv_row(
    rows,
    fields,
    column + 1,
    column == 0 && state != Closed && text.trim().is_empty(),
    row_line,
    source,
  )
  rows
}

///|
priv struct CsvTable {
  columns : Map[String, Int32]
  width : Int32
  rows : ArrayView[CsvRow]
}

///|
fn read_csv_table(
  input : String,
  source : String,
  keep : Array[String],
) -> CsvTable raise ClockError {
  let rows = parse_csv(input, source, keep~)
  guard !rows.is_empty() else {
    raise InvalidInput(source, "Missing CSV header")
  }
  let columns : Map[String, Int32] = Map([])
  let names : Map[String, Bool] = Map([])
  for field in rows[0].fields {
    let name = field.trim().to_owned()
    guard !name.is_empty() && !names.contains(name) else {
      raise InvalidInput(source, "Empty or duplicate CSV header: \{name}")
    }
    names.set(name, true)
    if keep.contains(name) {
      columns.set(name, columns.length())
    }
  }
  { columns, width: rows[0].fields.length(), rows: rows[1:], }
}

///|
fn check_csv_row(
  row : CsvRow,
  width : Int32,
  source : String,
) -> String raise ClockError {
  let here = "\{source} line \{row.line}"
  guard row.width == width else {
    raise InvalidInput(here, "Wrong number of CSV fields")
  }
  here
}

///|
fn read_timestamp(value : String, source : String) -> Double raise ClockError {
  let time_s = @string.parse_double(value.trim()) catch {
    _ => raise InvalidInput(source, "Invalid device_time_s")
  }
  guard time_s.is_finite() else {
    raise InvalidInput(source, "device_time_s must be finite")
  }
  if time_s == 0.0 && nonzero_mantissa(value.trim()) {
    raise InvalidInput(source, "Nonzero device_time_s underflowed to zero")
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
