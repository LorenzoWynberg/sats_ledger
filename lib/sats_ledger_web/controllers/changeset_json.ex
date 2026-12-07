defmodule SatsLedgerWeb.ChangesetJSON do
  @doc "Renders changeset errors as `{\"errors\": {field: [message]}}`."
  def error(%{changeset: changeset}) do
    %{errors: Ecto.Changeset.traverse_errors(changeset, &translate_error/1)}
  end

  # Fills "%{count}"-style placeholders in a message with the validation options.
  defp translate_error({msg, opts}) do
    Enum.reduce(opts, msg, fn {key, value}, acc ->
      String.replace(acc, "%{#{key}}", fn _ -> to_string(value) end)
    end)
  end
end
