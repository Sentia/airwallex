# frozen_string_literal: true

RSpec.describe Airwallex::Client do
  let(:config) do
    Airwallex::Configuration.new.tap do |c|
      c.api_key = "test_api_key"
      c.client_id = "test_client_id"
      c.environment = :sandbox
    end
  end

  subject(:client) { described_class.new(config) }

  describe "#initialize" do
    it "requires valid configuration" do
      invalid_config = Airwallex::Configuration.new
      expect { described_class.new(invalid_config) }.to raise_error(Airwallex::ConfigurationError)
    end

    it "initializes with valid configuration" do
      expect(client).to be_a(described_class)
    end
  end

  describe "#authenticate!" do
    let(:success_response) do
      {
        status: 200,
        body: { token: "test_token_123" }.to_json,
        headers: { "Content-Type" => "application/json" }
      }
    end

    before { stub_login(token: "test_token_123") }

    it "exchanges credentials for access token" do
      token = client.authenticate!
      expect(token).to eq("test_token_123")
    end

    it "stores access token" do
      client.authenticate!
      expect(client.access_token).to eq("test_token_123")
    end

    it "stores token expiration time" do
      client.authenticate!
      expect(client.token_expires_at).to be_a(Time)
      expect(client.token_expires_at).to be > Time.now
    end

    it "sends correct headers" do
      stub = stub_request(:post, "#{BASE_URL}#{LOGIN_PATH}")
        .with(
          headers: {
            "x-client-id" => "test_client_id",
            "x-api-key" => "test_api_key"
          }
        )
        .to_return(success_response)

      client.authenticate!
      expect(stub).to have_been_requested
    end

    context "with invalid credentials" do
      let(:error_response) do
        {
          status: 401,
          body: { code: "authentication_failed", message: "Invalid credentials" }.to_json,
          headers: { "Content-Type" => "application/json" }
        }
      end

      before do
        stub_request(:post, "#{BASE_URL}#{LOGIN_PATH}")
          .to_return(error_response)
      end

      it "raises AuthenticationError" do
        expect { client.authenticate! }.to raise_error(Airwallex::AuthenticationError)
      end
    end
  end

  describe "#token_expired?" do
    it "returns true when token is nil" do
      expect(client.token_expired?).to be true
    end

    it "returns false when token is valid" do
      client.instance_variable_set(:@access_token, "token")
      client.instance_variable_set(:@token_expires_at, Time.now + 600)
      expect(client.token_expired?).to be false
    end

    it "returns true when token is near expiration" do
      client.instance_variable_set(:@access_token, "token")
      client.instance_variable_set(:@token_expires_at, Time.now + 60) # 1 minute left
      expect(client.token_expired?).to be true
    end
  end

  describe "#ensure_authenticated!" do
    before { stub_login(token: "test_token_123") }

    it "authenticates when token is expired" do
      expect(client.access_token).to be_nil
      client.ensure_authenticated!
      expect(client.access_token).to eq("test_token_123")
    end

    it "does not re-authenticate when token is valid" do
      client.instance_variable_set(:@access_token, "existing_token")
      client.instance_variable_set(:@token_expires_at, Time.now + 600)

      client.ensure_authenticated!
      expect(client.access_token).to eq("existing_token")
    end
  end

  describe "logging" do
    let(:log) { StringIO.new }
    let(:config) do
      Airwallex::Configuration.new.tap do |c|
        c.api_key = "secret_api_key_123"
        c.client_id = "test_client_id"
        c.environment = :sandbox
        c.logger = Logger.new(log)
      end
    end

    before do
      stub_login(token: "secret_bearer_token")
      stub_request(:get, "#{BASE_URL}/api/v1/rfis").to_return(
        status: 200, body: { items: [] }.to_json, headers: { "Content-Type" => "application/json" }
      )
      stub_request(:post, "#{Airwallex::Configuration::SANDBOX_FILES_URL}/api/v1/files/upload").to_return(
        status: 201, body: { file_id: "file_1" }.to_json, headers: { "Content-Type" => "application/json" }
      )
    end

    it "masks the API key, bearer token and login token on both connections" do
      client.get("/api/v1/rfis")
      client.upload("/api/v1/files/upload",
                    Faraday::Multipart::FilePart.new(StringIO.new("file bytes"), "text/plain", "a.txt"))

      output = log.string
      expect(output).to include("/api/v1/authentication/login", "/api/v1/rfis", "/api/v1/files/upload")
      expect(output).not_to include("secret_api_key_123", "secret_bearer_token")
      expect(output).to include('x-api-key: "[FILTERED]"', 'Authorization: "Bearer [FILTERED]"',
                                '"token":"[FILTERED]"')
    end

    it "never logs upload bodies" do
      client.upload("/api/v1/files/upload",
                    Faraday::Multipart::FilePart.new(StringIO.new("very private file bytes"), "text/plain", "a.txt"))

      expect(log.string).not_to include("very private file bytes")
    end
  end

  describe "#files_connection" do
    it "points at the files host" do
      expect(client.files_connection.url_prefix.to_s).to eq("#{Airwallex::Configuration::SANDBOX_FILES_URL}/")
    end

    it "does not default Content-Type to JSON" do
      expect(client.files_connection.headers["Content-Type"]).to be_nil
      expect(client.files_connection.headers["User-Agent"]).to match(/Airwallex-Ruby/)
    end

    it "has no JSON request encoding or Idempotency middleware" do
      handlers = client.files_connection.builder.handlers

      expect(handlers).not_to include(Airwallex::Middleware::Idempotency, Faraday::Request::Json)
      expect(handlers).to include(Faraday::Multipart::Middleware, Airwallex::Middleware::AuthRefresh)
    end
  end

  describe "#connection" do
    it "creates Faraday connection" do
      expect(client.connection).to be_a(Faraday::Connection)
    end

    it "sets correct base URL" do
      expect(client.connection.url_prefix.to_s).to eq("#{BASE_URL}/")
    end

    it "includes required headers" do
      headers = client.connection.headers
      expect(headers["Content-Type"]).to eq("application/json")
      expect(headers["User-Agent"]).to match(/Airwallex-Ruby/)
    end

    it "does not send x-api-version by default" do
      expect(client.connection.headers).not_to have_key("x-api-version")
    end

    it "sends x-api-version only when explicitly configured" do
      config.api_version = "2026-08-21"
      versioned_client = described_class.new(config)

      expect(versioned_client.connection.headers["x-api-version"]).to eq("2026-08-21")
    end
  end

  describe "retryable status responses" do
    let(:internal_error_response) do
      {
        status: 500,
        body: { code: "internal_error",
                message: "An internal error was encountered. Please try again later." }.to_json,
        headers: { "Content-Type" => "application/json;charset=ISO-8859-1" }
      }
    end

    before do
      stub_login(token: "test_token")
      # Keep the real retry options but skip the backoff waits
      allow_any_instance_of(Faraday::Retry::Middleware).to receive(:sleep)
    end

    it "raises APIError for a POST 500 instead of Faraday::RetriableResponse" do
      stub_request(:post, "#{BASE_URL}/api/v1/pa/payment_intents/int_1/confirm")
        .to_return(internal_error_response)

      expect { client.post("/api/v1/pa/payment_intents/int_1/confirm", {}) }
        .to raise_error(Airwallex::APIError) { |error|
          expect(error.message).to eq("An internal error was encountered. Please try again later.")
          expect(error.code).to eq("internal_error")
          expect(error.http_status).to eq(500)
        }
    end

    it "raises RateLimitError for a POST 429 without retrying" do
      stub = stub_request(:post, "#{BASE_URL}/api/v1/pa/payment_intents/create")
        .to_return(status: 429, body: { code: "too_many_requests", message: "Slow down" }.to_json,
                   headers: { "Content-Type" => "application/json" })

      expect { client.post("/api/v1/pa/payment_intents/create", {}) }
        .to raise_error(Airwallex::RateLimitError, "Slow down")
      expect(stub).to have_been_requested.once
    end

    it "retries a GET 503 and returns the successful body" do
      stub = stub_request(:get, "#{BASE_URL}/api/v1/rfis")
        .to_return({ status: 503, body: "" },
                   { status: 200, body: { items: [] }.to_json,
                     headers: { "Content-Type" => "application/json" } })

      expect(client.get("/api/v1/rfis")).to eq("items" => [])
      expect(stub).to have_been_requested.twice
    end

    it "raises APIError after exhausting GET retries" do
      stub = stub_request(:get, "#{BASE_URL}/api/v1/rfis").to_return(internal_error_response)

      expect { client.get("/api/v1/rfis") }
        .to raise_error(Airwallex::APIError, "An internal error was encountered. Please try again later.")
      expect(stub).to have_been_requested.times(client.send(:retry_options)[:max] + 1)
    end
  end

  describe "HTTP methods" do
    describe "#get" do
      it "responds to get" do
        expect(client).to respond_to(:get)
      end
    end

    describe "#post" do
      it "responds to post" do
        expect(client).to respond_to(:post)
      end
    end

    describe "#put" do
      it "responds to put" do
        expect(client).to respond_to(:put)
      end
    end

    describe "#patch" do
      it "responds to patch" do
        expect(client).to respond_to(:patch)
      end
    end

    describe "#delete" do
      it "responds to delete" do
        expect(client).to respond_to(:delete)
      end
    end
  end

  describe "#user_agent" do
    it "includes gem version" do
      user_agent = client.send(:user_agent)
      expect(user_agent).to include("Airwallex-Ruby/#{Airwallex::VERSION}")
    end

    it "includes Ruby version" do
      user_agent = client.send(:user_agent)
      expect(user_agent).to include("Ruby/#{RUBY_VERSION}")
    end
  end
end
