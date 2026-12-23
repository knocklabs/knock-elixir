defmodule Knock.UserTokensTest do
  use ExUnit.Case, async: true

  alias Knock.UserTokens

  setup_all do
    jwk = JOSE.JWK.generate_key({:rsa, 2048})
    {_, pem} = JOSE.JWK.to_pem(jwk)
    {:ok, jwk: jwk, pem: pem}
  end

  defp verify!(jwk, token) do
    assert {true, %JOSE.JWT{fields: claims}, %JOSE.JWS{fields: header}} =
             JOSE.JWT.verify_strict(jwk, ["RS256"], token)

    {claims, header}
  end

  test "signs a token for the user with a one hour expiry", %{jwk: jwk, pem: pem} do
    assert {:ok, token} = UserTokens.sign("user_1", signing_key: pem)

    {claims, header} = verify!(jwk, token)
    assert header["typ"] == "JWT"
    assert claims["sub"] == "user_1"
    assert claims["exp"] - claims["iat"] == 3600
    refute Map.has_key?(claims, "grants")
    refute Map.has_key?(claims, "grants_version")
    refute Map.has_key?(claims, "explicit_grants")
    refute Map.has_key?(claims, "jti")
  end

  test "accepts a base64-encoded PEM and a custom expiry", %{jwk: jwk, pem: pem} do
    assert {:ok, token} =
             UserTokens.sign("user_1", signing_key: Base.encode64(pem), expires_in_seconds: 60)

    {claims, _} = verify!(jwk, token)
    assert claims["exp"] - claims["iat"] == 60
  end

  test "accepts a line-wrapped base64-encoded PEM with a trailing newline", %{jwk: jwk, pem: pem} do
    wrapped =
      pem
      |> Base.encode64()
      |> String.graphemes()
      |> Enum.chunk_every(76)
      |> Enum.map_join("\n", &Enum.join/1)

    assert {:ok, token} = UserTokens.sign("user_1", signing_key: wrapped <> "\n")
    verify!(jwk, token)
  end

  test "rejects keys that aren't RSA private keys", %{jwk: jwk} do
    {_, public_pem} = jwk |> JOSE.JWK.to_public() |> JOSE.JWK.to_pem()
    assert UserTokens.sign("user_1", signing_key: public_pem) == {:error, :invalid_signing_key}

    {_, ec_pem} = {:ec, "P-256"} |> JOSE.JWK.generate_key() |> JOSE.JWK.to_pem()
    assert UserTokens.sign("user_1", signing_key: ec_pem) == {:error, :invalid_signing_key}
  end

  test "adds a jti when requested", %{jwk: jwk, pem: pem} do
    {:ok, token} = UserTokens.sign("user_1", signing_key: pem, generate_jti: true)

    {claims, _} = verify!(jwk, token)

    assert claims["jti"] =~
             ~r/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/
  end

  test "merges grants per entity", %{jwk: jwk, pem: pem} do
    project = %{type: :object, collection: "projects", id: "p1"}

    grants = [
      UserTokens.build_grant(project, [UserTokens.slack_channels_read()]),
      UserTokens.build_grant(project, [UserTokens.channel_data_read()]),
      UserTokens.build_grant(%{type: :tenant, id: "t1"}, [UserTokens.ms_teams_channels_read()]),
      UserTokens.build_grant(%{type: :user, id: "user_1"}, [UserTokens.user_feed_read()])
    ]

    {:ok, token} = UserTokens.sign("user_1", signing_key: pem, grants: grants)

    {claims, _} = verify!(jwk, token)

    assert claims["grants"] == %{
             "https://api.knock.app/v1/objects/projects/p1" => %{
               "slack/channels_read" => [],
               "channel_data/read" => []
             },
             "https://api.knock.app/v1/objects/$tenants/t1" => %{"ms_teams/channels_read" => []},
             "https://api.knock.app/v1/users/user_1" => %{"user/feed_read" => []}
           }
  end

  test "includes every new grant", %{jwk: jwk, pem: pem} do
    grants = [
      UserTokens.build_grant(%{type: :tenant, id: "t1"}, [
        UserTokens.slack_channels_write(),
        UserTokens.ms_teams_channels_write()
      ]),
      UserTokens.build_grant(%{type: :user, id: "user_1"}, [
        UserTokens.message_read(),
        UserTokens.message_update(),
        UserTokens.message_delete(),
        UserTokens.feed_read(),
        UserTokens.feed_update(),
        UserTokens.guide_read(),
        UserTokens.guide_update(),
        UserTokens.preference_center_read(),
        UserTokens.schedule_read()
      ])
    ]

    {:ok, token} = UserTokens.sign("user_1", signing_key: pem, grants: grants)

    {claims, _} = verify!(jwk, token)

    assert claims["grants"] == %{
             "https://api.knock.app/v1/objects/$tenants/t1" => %{
               "slack/channels_write" => [],
               "ms_teams/channels_write" => []
             },
             "https://api.knock.app/v1/users/user_1" => %{
               "message/read" => [],
               "message/update" => [],
               "message/delete" => [],
               "feed/read" => [],
               "feed/update" => [],
               "guide/read" => [],
               "guide/update" => [],
               "preference_center/read" => [],
               "schedule/read" => []
             }
           }
  end

  test "includes the user, preference and object grants", %{jwk: jwk, pem: pem} do
    grants = [
      UserTokens.build_grant(%{type: :user, id: "user_1"}, [
        UserTokens.user_read(),
        UserTokens.user_write(),
        UserTokens.user_feed_write(),
        UserTokens.user_guide_read(),
        UserTokens.user_guide_write(),
        UserTokens.preferences_read(),
        UserTokens.preferences_write()
      ]),
      UserTokens.build_grant(%{type: :object, collection: "projects", id: "p1"}, [
        UserTokens.preferences_read(),
        UserTokens.preferences_write(),
        UserTokens.object_read(),
        UserTokens.object_write()
      ])
    ]

    {:ok, token} = UserTokens.sign("user_1", signing_key: pem, grants: grants)

    {claims, _} = verify!(jwk, token)

    assert claims["grants"] == %{
             "https://api.knock.app/v1/users/user_1" => %{
               "user/read" => [],
               "user/write" => [],
               "user/feed_write" => [],
               "user/guide_read" => [],
               "user/guide_write" => [],
               "preferences/read" => [],
               "preferences/write" => []
             },
             "https://api.knock.app/v1/objects/projects/p1" => %{
               "preferences/read" => [],
               "preferences/write" => [],
               "object/read" => [],
               "object/write" => []
             }
           }
  end

  test "sets the grants version", %{jwk: jwk, pem: pem} do
    for version <- [1, 2] do
      {:ok, token} = UserTokens.sign("user_1", signing_key: pem, grants_version: version)

      {claims, _} = verify!(jwk, token)
      assert claims["grants_version"] == version
    end
  end

  test "raises for an unsupported grants version", %{pem: pem} do
    for version <- [0, 3, "2"] do
      assert_raise ArgumentError, ~r/unsupported :grants_version/, fn ->
        UserTokens.sign("user_1", signing_key: pem, grants_version: version)
      end
    end
  end

  test "sets explicit grants only when true", %{jwk: jwk, pem: pem} do
    {:ok, token} = UserTokens.sign("user_1", signing_key: pem, explicit_grants: true)
    {claims, _} = verify!(jwk, token)
    assert claims["explicit_grants"] == true

    {:ok, token} = UserTokens.sign("user_1", signing_key: pem, explicit_grants: false)
    {claims, _} = verify!(jwk, token)
    refute Map.has_key?(claims, "explicit_grants")
  end

  test "build_grant/2" do
    assert UserTokens.build_grant(%{type: :user, id: "u1"}, [UserTokens.channel_data_write()]) ==
             %{entity: "https://api.knock.app/v1/users/u1", grants: %{"channel_data/write" => []}}
  end

  test "returns an error for a missing or invalid signing key" do
    System.delete_env("KNOCK_SIGNING_KEY")
    assert UserTokens.sign("user_1") == {:error, :missing_signing_key}
    assert UserTokens.sign("user_1", signing_key: "nope") == {:error, :invalid_signing_key}

    assert UserTokens.sign("user_1", signing_key: "-----BEGIN PRIVATE KEY-----\nnope") ==
             {:error, :invalid_signing_key}
  end
end
