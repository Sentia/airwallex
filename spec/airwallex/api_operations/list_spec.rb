# frozen_string_literal: true

require "spec_helper"

RSpec.describe Airwallex::APIOperations::List do
  let(:test_class) do
    Class.new(Airwallex::APIResource) do
      extend Airwallex::APIOperations::List

      def self.resource_path
        "/api/v1/test_resources"
      end
    end
  end

  before do
    stub_const("TestResource", test_class)
  end

  describe ".list" do
    let(:list_response) do
      {
        items: [
          { id: "test_1", name: "Item 1", value: 100 },
          { id: "test_2", name: "Item 2", value: 200 }
        ],
        has_more: false
      }
    end

    before do
      stub_request(:get, "#{BASE_URL}/api/v1/test_resources")
        .with(query: { page_size: 10 })
        .to_return(
          status: 200,
          body: list_response.to_json,
          headers: { "Content-Type" => "application/json" }
        )
    end

    it "lists resources" do
      list = TestResource.list(page_size: 10)

      expect(list).to be_a(Airwallex::ListObject)
      expect(list.size).to eq(2)
    end

    it "returns ListObject with correct resource class" do
      list = TestResource.list(page_size: 10)

      expect(list.data).to all(be_a(TestResource))
      expect(list.first.id).to eq("test_1")
      expect(list.last.id).to eq("test_2")
    end

    it "sends GET request with query params" do
      TestResource.list(page_size: 10)

      expect(WebMock).to have_requested(:get, "#{BASE_URL}/api/v1/test_resources")
        .with(query: { page_size: 10 })
    end

    it "passes filters to API" do
      stub_request(:get, "#{BASE_URL}/api/v1/test_resources")
        .with(query: { page_size: 20, status: "active" })
        .to_return(
          status: 200,
          body: list_response.to_json,
          headers: { "Content-Type" => "application/json" }
        )

      TestResource.list(page_size: 20, status: "active")

      expect(WebMock).to have_requested(:get, "#{BASE_URL}/api/v1/test_resources")
        .with(query: { page_size: 20, status: "active" })
    end
  end

  describe "pagination with headers" do
    let(:headers) { { "x-on-behalf-of" => "acct_123" } }

    def stub_page(query, body)
      stub_request(:get, "#{BASE_URL}/api/v1/test_resources")
        .with(query: query, headers: headers)
        .to_return(
          status: 200,
          body: body.to_json,
          headers: { "Content-Type" => "application/json" }
        )
    end

    it "sends the headers on the next cursor page" do
      stub_page({ page_size: 1 }, { items: [{ id: "test_1" }], has_more: true, next_cursor: "cur_2" })
      stub_page({ page_size: 1, next_cursor: "cur_2" }, { items: [{ id: "test_2" }], has_more: false })

      page = TestResource.list({ page_size: 1 }, headers: headers).next_page

      expect(page.map(&:id)).to eq(["test_2"])
      expect(WebMock).to have_requested(:get, "#{BASE_URL}/api/v1/test_resources")
        .with(query: { page_size: 1, next_cursor: "cur_2" }, headers: headers)
    end

    it "sends the headers on the next offset page" do
      stub_page({ page_size: 1 }, { items: [{ id: "test_1" }], has_more: true })
      stub_page({ page_size: 1, offset: 1 }, { items: [{ id: "test_2" }], has_more: false })

      page = TestResource.list({ page_size: 1 }, headers: headers).next_page

      expect(page.map(&:id)).to eq(["test_2"])
      expect(WebMock).to have_requested(:get, "#{BASE_URL}/api/v1/test_resources")
        .with(query: { page_size: 1, offset: 1 }, headers: headers)
    end

    it "sends the headers on every page of auto_paging_each" do
      stub_page({ page_size: 1 }, { items: [{ id: "test_1" }], has_more: true, next_cursor: "cur_2" })
      stub_page({ page_size: 1, next_cursor: "cur_2" }, { items: [{ id: "test_2" }], has_more: true, next_cursor: "cur_3" })
      stub_page({ page_size: 1, next_cursor: "cur_3" }, { items: [{ id: "test_3" }], has_more: false })

      ids = TestResource.list({ page_size: 1 }, headers: headers).auto_paging_each.map(&:id)

      expect(ids).to eq(%w[test_1 test_2 test_3])
      expect(WebMock).to have_requested(:get, %r{\A#{BASE_URL}/api/v1/test_resources})
        .with(headers: headers).times(3)
    end

    it "still pages without extra headers when none were given" do
      stub_request(:get, "#{BASE_URL}/api/v1/test_resources")
        .with(query: { page_size: 1, next_cursor: "cur_2" })
        .to_return(
          status: 200,
          body: { items: [{ id: "test_2" }], has_more: false }.to_json,
          headers: { "Content-Type" => "application/json" }
        )
      stub_request(:get, "#{BASE_URL}/api/v1/test_resources")
        .with(query: { page_size: 1 })
        .to_return(
          status: 200,
          body: { items: [{ id: "test_1" }], has_more: true, next_cursor: "cur_2" }.to_json,
          headers: { "Content-Type" => "application/json" }
        )

      page = TestResource.list(page_size: 1).next_page

      expect(page.map(&:id)).to eq(["test_2"])
      expect(WebMock).not_to have_requested(:get, %r{\A#{BASE_URL}/api/v1/test_resources})
        .with(headers: { "x-on-behalf-of" => /.*/ })
    end
  end
end
