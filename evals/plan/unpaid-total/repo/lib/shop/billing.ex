defmodule Shop.Billing do
  @moduledoc "Invoices and what members owe."
  import Ecto.Query
  alias Shop.Accounts.Member
  alias Shop.Billing.Invoice

  @doc "The member's invoices, newest first."
  def list_invoices(%Member{id: id}),
    do: Shop.Repo.all(from i in Invoice, where: i.member_id == ^id, order_by: [desc: i.inserted_at])
end
