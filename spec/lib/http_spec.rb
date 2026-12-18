# frozen_string_literal: true

RSpec.describe DiscourseVetter::Http do
  it "sends query, headers and body, and reads headers case-insensitively" do
    stub_request(:post, "https://api.example.com/path?a=1&b=2").with(
      body: "x=1",
      headers: {
        "Key" => "secret",
      },
    ).to_return(status: 201, body: "ok", headers: { "X-RateLimit-Remaining" => "41" })

    response =
      described_class.request(
        :post,
        "https://api.example.com/path?a=1",
        query: {
          b: 2,
        },
        headers: {
          "Key" => "secret",
        },
        body: "x=1",
      )

    expect(response.status).to eq(201)
    expect(response.body).to eq("ok")
    expect(response.headers["x-ratelimit-remaining"]).to eq("41")
    expect(response.headers["X-RateLimit-Remaining"]).to eq("41")
  end

  it "streams the body to a block instead of collecting it" do
    stub_request(:get, "https://lists.example.com/drop.txt").to_return(
      status: 200,
      body: "192.0.2.0/24\n",
    )

    chunks = []
    response =
      described_class.request(:get, "https://lists.example.com/drop.txt") { |c| chunks << c }

    expect(chunks.join).to eq("192.0.2.0/24\n")
    expect(response.body).to be_nil
  end

  it "wraps network errors without leaking credentials from the URL" do
    stub_request(:get, /lists\.example\.com/).to_raise(
      SocketError.new("failed for https://user:pass@lists.example.com/x"),
    )

    expect {
      described_class.request(:get, "https://user:pass@lists.example.com/x")
    }.to raise_error(DiscourseVetter::Http::Error) { |e|
      expect(e.message).to start_with("SocketError")
      expect(e.message).not_to include("pass")
    }
  end

  it "hides secret-looking query parameters in error messages" do
    stub_request(:get, /lists\.example\.com/).to_raise(
      SocketError.new(
        "failed for https://lists.example.com/x?api_key=SECRET1&page=2&token=SECRET2",
      ),
    )

    expect {
      described_class.request(:get, "https://lists.example.com/x?api_key=SECRET1&token=SECRET2")
    }.to raise_error(DiscourseVetter::Http::Error) { |e|
      expect(e.message).not_to include("SECRET")
      expect(e.message).to include("api_key=[hidden]", "page=2", "token=[hidden]")
    }
  end

  it "wraps timeouts" do
    stub_request(:get, "https://api.example.com/slow").to_raise(Net::OpenTimeout)

    expect { described_class.request(:get, "https://api.example.com/slow") }.to raise_error(
      DiscourseVetter::Http::Error,
      /OpenTimeout/,
    )
  end

  it "lets Vetter's own errors from the block pass through" do
    stub_request(:get, "https://lists.example.com/big.txt").to_return(status: 200, body: "x" * 10)

    expect {
      described_class.request(:get, "https://lists.example.com/big.txt") do |_chunk|
        raise DiscourseVetter::Sources::Blocklists::TooLargeError
      end
    }.to raise_error(DiscourseVetter::Sources::Blocklists::TooLargeError)
  end
end
