defmodule Shop.Accounts.Member do
  @moduledoc "A member."
  use Ecto.Schema

  schema "members" do
    field :name, :string
    field :email, :string
    timestamps()
  end
end
