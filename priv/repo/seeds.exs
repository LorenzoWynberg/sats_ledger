# Script for populating the database. You can run it as:
#
#     mix run priv/repo/seeds.exs
#
# It is safe to run more than once: it only inserts what is missing.

import Ecto.Query

alias SatsLedger.Repo
alias SatsLedger.Ledger.Account

# The external account stands for the world outside the ledger. Money enters
# the ledger as a transfer from it, which is why it is the one account allowed
# to go negative. `kind` is set on the struct because Account.changeset/2
# deliberately refuses to take it from input.
unless Repo.exists?(from a in Account, where: a.kind == "external") do
  Repo.insert!(%Account{name: "external", kind: "external"})
end
