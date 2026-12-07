# Writing Elixir

- Lists do not support index access with the access syntax: `list[i]` is invalid. Use `Enum.at/2`, pattern matching or `List`.
- Variables are immutable but can be rebound. Block expressions (`if`, `case`, `cond`) return a value: bind the result outside the block, never rebind inside it.

      # INVALID: the rebinding inside `if` is lost
      if valid?, do: amount = amount * 2

      # VALID
      amount = if valid?, do: amount * 2, else: amount

- Never nest multiple modules in one file — it causes cyclic dependencies and compile errors.
- Never use access syntax (`struct[:field]`) on structs; they do not implement Access. Use `struct.field`, or `Ecto.Changeset.get_field/2` for changesets.
- Use the standard library (`Time`, `Date`, `DateTime`, `Calendar`) for dates and times; add no date library unless parsing requires `date_time_parser`.
- Never call `String.to_atom/1` on user input.
- Predicate functions end in `?` and do not start with `is_`; `is_` names are for guards.
- OTP primitives such as `DynamicSupervisor` and `Registry` need a name in the child spec — `{DynamicSupervisor, name: MyApp.MyDynamicSup}` — then address them by it.
- Use `Task.async_stream/3` for concurrent enumeration with back-pressure, usually with `timeout: :infinity`.
