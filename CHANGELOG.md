# Changelog

## 1.2.0

- Repeating reminders: `reminders_add` and `reminders_update` take `repeat` (daily, weekly,
  monthly, yearly), `interval` and `repeat_until` (inclusive); an empty `repeat` on update stops
  it. Reminders show their rule as `repeat`, `interval`, `repeat_until` and `repeat_count`.
- Repeating events: `calendar_add_event` and `calendar_update_event` take the same inputs. On
  update a repeat change applies to this occurrence and the ones after it ("this and future
  events"); an empty `repeat` makes it the last. `calendar_events` shows the rule.

## 1.1.0

- Travel time on calendar events (`travel`, `travel_from`, `travel_home`, `travel_mode`).

## 1.0.0

- First public release.
