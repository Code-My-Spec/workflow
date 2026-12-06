defmodule Shop.Billing.Invoice do
  @moduledoc "An invoice of a member: its amount, and when it was paid, if it was."
  use Ecto.Schema

  schema "invoices" do
    field :member_id, :id
    field :amount, :decimal
    field :paid_at, :utc_datetime
    timestamps()
  end
end
