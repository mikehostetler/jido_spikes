defmodule Jido.OpenWorkflow.CTK.HTTP do
  use Jido.Action, name: "ows_ctk_http"

  alias Jido.Action.Output
  import Plug.Conn

  @impl Jido.Action
  def run(%{"method" => "get", "endpoint" => endpoint} = params, _context) do
    {url, authentication} =
      case endpoint do
        %{"uri" => uri} -> {uri, Map.get(endpoint, "authentication", %{})}
        uri -> {uri, %{}}
      end

    auth =
      case authentication do
        %{"basic" => %{"username" => name, "password" => password}} -> [auth: {:basic, name <> ":" <> password}]
        %{} -> []
      end

    case Req.get([url: url, retry: false, plug: &request/1] ++ auth) do
      {:ok, %Req.Response{status: 200} = response} ->
        output =
          if params["output"] == "response" do
            %{
              "request" => %{"method" => "GET", "uri" => url, "headers" => %{}},
              "headers" => response.headers,
              "statusCode" => response.status,
              "content" => response.body
            }
          else
            response.body
          end

        {:ok, if(is_map(output), do: output, else: Output.raw(output))}

      {:ok, %Req.Response{status: status}} ->
        {:error,
         Jido.Error.execution_error("CTK fixture returned an HTTP error", %{
           ows_error: %{
             "type" => "https://open-workflow-specification.org/spec/1.0.0/errors/communication",
             "status" => status,
             "title" => Plug.Conn.Status.reason_phrase(status)
           },
           retry: false
         })}

      other ->
        {:error, Jido.Error.execution_error("CTK fixture request failed", %{response: inspect(other)})}
    end
  end

  defp request(%{host: "petstore.swagger.io", path_info: ["v2", "pet", "findByStatus"]} = conn) do
    case fetch_query_params(conn) do
      %{query_params: %{"status" => "available"}} -> json(conn, [pet(1)])
      _ -> send_resp(conn, 400, "")
    end
  end

  defp request(%{host: "petstore.swagger.io", path_info: ["v2", "pet", id]} = conn) when id in ["1", "2"] do
    json(conn, pet(String.to_integer(id)))
  end

  defp request(%{host: "petstore.swagger.io", path_info: ["v2", "pet", "getPetByName", "Milou"]} = conn),
    do: send_resp(conn, 404, "")

  defp request(%{host: "httpbin.org", path_info: ["basic-auth", name, password]} = conn) do
    if get_req_header(conn, "authorization") == ["Basic " <> Base.encode64(name <> ":" <> password)] do
      json(conn, %{"authenticated" => true, "user" => name})
    else
      send_resp(conn, 401, "")
    end
  end

  defp request(conn), do: send_resp(conn, 404, "")

  defp pet(id), do: %{"id" => id, "name" => "CTK pet", "status" => "available"}

  defp json(conn, data),
    do: conn |> put_resp_content_type("application/json") |> send_resp(200, JSON.encode!(data))
end

defmodule Jido.OpenWorkflow.CTK.OpenAPI do
  use Jido.Action, name: "ows_ctk_openapi"

  @operations %{
    "findPetsByStatus" => {"https://petstore.swagger.io/v2/pet/findByStatus?status=", "status"},
    "getPetById" => {"https://petstore.swagger.io/v2/pet/", "petId"}
  }

  @impl Jido.Action
  def run(
        %{
          "document" => %{"endpoint" => "https://petstore.swagger.io/v2/swagger.json"},
          "operationId" => operation,
          "parameters" => params
        } = input,
        _context
      ) do
    {endpoint, key} = Map.fetch!(@operations, operation)
    url = endpoint <> (params |> Map.fetch!(key) |> to_string() |> URI.encode(&URI.char_unreserved?/1))
    # Invoke the fixture Action through the normal Action validation boundary.
    Jido.Exec.run(Jido.OpenWorkflow.CTK.HTTP, %{"method" => "get", "endpoint" => url, "output" => input["output"]})
  end
end
