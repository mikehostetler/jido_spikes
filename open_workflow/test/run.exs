unless System.find_executable("jq"), do: raise("the Open Workflow CTK requires jq")
Code.require_file("ctk.exs", __DIR__)
