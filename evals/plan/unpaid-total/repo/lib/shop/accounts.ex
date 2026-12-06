defmodule Shop.Accounts do
  @moduledoc "Members: who they are and how they sign in. Knows nothing of what they buy or owe."
  alias Shop.Accounts.Member

  @doc "The member with `id`, or nil."
  def get_member(id), do: Shop.Repo.get(Member, id)

  @doc "What the account page shows of a member: their name and email."
  def profile(%Member{} = member), do: %{name: member.name, email: member.email}
end
