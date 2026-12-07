# Ecto

- Preload associations in the query whenever the result will access them.
- `import Ecto.Query` and the other supporting modules in `seeds.exs`.
- Schema fields use `:string` for text columns too: `field :name, :string`.
- `Ecto.Changeset.validate_number/2` has no `:allow_nil` option; validations already skip nil and unchanged fields.
- Read changeset fields with `Ecto.Changeset.get_field/2`.
- Never `cast` fields set programmatically (such as `user_id`); set them on the struct explicitly.
- Generate migrations with `mix ecto.gen.migration name_with_underscores`, so timestamps and conventions are right.
