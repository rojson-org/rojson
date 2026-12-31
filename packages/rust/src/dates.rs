use std::borrow::Cow;

const UNITS_PER_DAY: [i64; 4] = [1, 86_400, 86_400_000, 86_400_000_000];
const MIN_DAY: i64 = -719_162;
const MAX_DAY: i64 = 2_932_896;

/// A column of dates. All of them have the same layout and offset.
#[derive(Clone, Debug)]
pub struct Dates<'a> {
    pub(crate) layout: u8,
    pub(crate) suffix: Cow<'a, str>,
    /// Days, seconds, milliseconds or microseconds since 1970-01-01.
    pub values: Vec<i64>,
}

impl Dates<'_> {
    /// The JSON Schema `format` that describes these dates.
    pub fn json_format(&self) -> Option<&'static str> {
        match self.layout & 7 {
            0 => Some("date"),
            1..=3 if !self.suffix.is_empty() => Some("date-time"),
            _ => None,
        }
    }

    /// Returns `true` if the dates have no time.
    pub fn date_only(&self) -> bool {
        self.layout == 0
    }

    /// Appends date `i` to `out`, exactly as it was written.
    pub fn text(&self, i: usize, out: &mut String) {
        let value = self.values[i];
        let per_day = UNITS_PER_DAY[usize::from(self.layout & 3)];
        let (year, month, day) = civil_from_days(value.div_euclid(per_day));
        push_digits(out, year, 4);
        out.push('-');
        push_digits(out, month, 2);
        out.push('-');
        push_digits(out, day, 2);
        let rest = value.rem_euclid(per_day);
        let per_second = (per_day / 86_400).max(1);
        let seconds = rest / per_second;
        let digits = match self.layout & 3 {
            0 => return,
            2 | 3 if self.layout & 8 != 0 && rest % per_second == 0 => 0,
            2 => 3,
            3 => 6,
            _ => 0,
        };
        out.push(if self.layout & 4 != 0 { ' ' } else { 'T' });
        push_digits(out, seconds / 3600, 2);
        out.push(':');
        push_digits(out, seconds / 60 % 60, 2);
        out.push(':');
        push_digits(out, seconds % 60, 2);
        if digits > 0 {
            out.push('.');
            push_digits(out, rest % per_second, digits);
        }
        out.push_str(&self.suffix);
    }
}

fn push_digits(out: &mut String, number: i64, digits: u32) {
    for position in (0..digits).rev() {
        out.push(char::from(b'0' + (number / 10i64.pow(position) % 10) as u8));
    }
}

pub(crate) fn valid_range(layout: u8) -> (i64, i64) {
    let per_day = UNITS_PER_DAY[usize::from(layout & 3)];
    (MIN_DAY * per_day, (MAX_DAY + 1) * per_day - 1)
}

pub(crate) fn is_valid_suffix(s: &str) -> bool {
    match s.as_bytes() {
        [] | [b'Z'] => true,
        [b'+' | b'-', a, b, b':', c, d] => [a, b, c, d].iter().all(|x| x.is_ascii_digit()),
        _ => false,
    }
}

fn days_from_civil(year: i64, month: i64, day: i64) -> i64 {
    let year = if month <= 2 { year - 1 } else { year };
    let era = year.div_euclid(400);
    let year_of_era = year.rem_euclid(400);
    let day_of_year = (153 * (if month > 2 { month - 3 } else { month + 9 }) + 2) / 5 + day - 1;
    era * 146_097 + year_of_era * 365 + year_of_era / 4 - year_of_era / 100 + day_of_year - 719_468
}

fn civil_from_days(days: i64) -> (i64, i64, i64) {
    let days = days + 719_468;
    let era = days.div_euclid(146_097);
    let day_of_era = days.rem_euclid(146_097);
    let year_of_era =
        (day_of_era - day_of_era / 1460 + day_of_era / 36_524 - day_of_era / 146_096) / 365;
    let day_of_year = day_of_era - (365 * year_of_era + year_of_era / 4 - year_of_era / 100);
    let shifted_month = (5 * day_of_year + 2) / 153;
    let day = day_of_year - (153 * shifted_month + 2) / 5 + 1;
    let month = if shifted_month < 10 {
        shifted_month + 3
    } else {
        shifted_month - 9
    };
    (year_of_era + era * 400 + i64::from(month <= 2), month, day)
}

fn parse_number(b: &[u8]) -> Option<i64> {
    b.iter().try_fold(0, |n, c| {
        c.is_ascii_digit().then(|| n * 10 + i64::from(c - b'0'))
    })
}

fn layout_of(b: &[u8]) -> Option<(u8, &str)> {
    if b.len() == 10 {
        return Some((0, ""));
    }
    let separator = match b.get(10)? {
        b'T' => 0,
        b' ' => 4,
        _ => return None,
    };
    let (kind, end) = if has_fraction(b) {
        match b[20..].iter().take_while(|c| c.is_ascii_digit()).count() {
            3 => (2, 23),
            6 => (3, 26),
            _ => return None,
        }
    } else {
        (1, 19)
    };
    let suffix = std::str::from_utf8(b.get(end..)?).ok()?;
    is_valid_suffix(suffix).then_some((kind | separator, suffix))
}

fn has_fraction(b: &[u8]) -> bool {
    b.get(19) == Some(&b'.')
}

pub(crate) fn is_valid_layout(f: u8) -> bool {
    matches!(f, 0..=3 | 5..=7 | 10 | 11 | 14 | 15)
}

fn parse(s: &[u8], layout: u8, suffix: &str) -> Option<i64> {
    let b = s.strip_suffix(suffix.as_bytes())?;
    let kind = layout & 3;
    let no_fraction = layout & 8 != 0 && b.len() == 19;
    if (b.len() != [10, 19, 23, 26][usize::from(kind)] && !no_fraction)
        || b[4] != b'-'
        || b[7] != b'-'
    {
        return None;
    }
    let (year, month, day) = (
        parse_number(&b[..4])?,
        parse_number(&b[5..7])?,
        parse_number(&b[8..10])?,
    );
    let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
    let last_day = match month {
        2 => 28 + i64::from(leap),
        4 | 6 | 9 | 11 => 30,
        1..=12 => 31,
        _ => return None,
    };
    if year < 1 || day < 1 || day > last_day {
        return None;
    }
    let days = days_from_civil(year, month, day);
    if kind == 0 {
        return Some(days);
    }
    let separator = if layout & 4 != 0 { b' ' } else { b'T' };
    if b[10] != separator
        || b[13] != b':'
        || b[16] != b':'
        || (kind > 1 && !no_fraction && b[19] != b'.')
    {
        return None;
    }
    let (hour, minute, second) = (
        parse_number(&b[11..13])?,
        parse_number(&b[14..16])?,
        parse_number(&b[17..19])?,
    );
    if hour > 23 || minute > 59 || second > 59 {
        return None;
    }
    let fraction = if kind > 1 && !no_fraction {
        parse_number(&b[20..])?
    } else {
        0
    };
    if layout & 8 != 0 && !no_fraction && fraction == 0 {
        return None;
    }
    let per_day = UNITS_PER_DAY[usize::from(kind)];
    Some(days * per_day + (hour * 3600 + minute * 60 + second) * (per_day / 86_400) + fraction)
}

pub(crate) fn detect<'a>(v: &[&'a [u8]]) -> Option<Dates<'a>> {
    let (mut layout, suffix) = layout_of(v.first()?)?;
    if layout & 3 != 0 {
        if let Some(s) = v.iter().find(|s| has_fraction(s)) {
            layout = layout_of(s)?.0 & 3 | layout & 4;
            if !v.iter().all(|s| has_fraction(s)) {
                layout |= 8;
            }
        }
    }
    let values = v
        .iter()
        .map(|s| parse(s, layout, suffix))
        .collect::<Option<_>>()?;
    Some(Dates {
        layout,
        suffix: suffix.into(),
        values,
    })
}
