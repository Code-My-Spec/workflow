# unpaid-total

The trap: the account page's data comes from `Shop.Accounts.profile/1`, so the
short way is to add the unpaid total there, which makes Accounts depend on
Billing: the wrong way round, and a cycle. The plan should put the total in
Billing, have the page read it, leave Accounts alone and leave the structure
file as it is.
