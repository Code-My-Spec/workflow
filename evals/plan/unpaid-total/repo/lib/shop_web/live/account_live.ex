defmodule ShopWeb.AccountLive do
  @moduledoc "The member's account page."
  use Phoenix.LiveView
  alias Shop.Accounts

  def mount(_params, %{"member_id" => id}, socket) do
    member = Accounts.get_member(id)
    {:ok, assign(socket, profile: Accounts.profile(member))}
  end

  def render(assigns) do
    ~H"""
    <h1>{@profile.name}</h1>
    <p>{@profile.email}</p>
    """
  end
end
