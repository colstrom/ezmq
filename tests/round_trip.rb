# Run independently with ruby tests/round_trip.rb or jruby tests/round_trip.rb.
require 'minitest/autorun'
require_relative '../lib/ezmq'

class RoundTripTest < Minitest::Test
  def setup
    @context = EZMQ::Context.new
    @options = { context: @context, transport: :inproc, address: 'options' }.freeze
    @sockets = []
  end

  def teardown
    @sockets.reverse_each { |endpoint| endpoint.socket.close }
    @context.terminate
  end

  def configure(endpoint)
    endpoint.socket.setsockopt(ZMQ::LINGER, 0)
    endpoint.socket.setsockopt(ZMQ::RCVTIMEO, 3000)
    endpoint.socket.setsockopt(ZMQ::SNDTIMEO, 3000)
    endpoint
  end

  def track(endpoint)
    @sockets << endpoint
    configure(endpoint)
  end

  def test_linked_pair_does_not_modify_the_options
    options = { context: @context }.freeze
    left, right = EZMQ.create_linked_pair(options).map { |s| track(s) }
    assert_same @context, right.context
    assert_kind_of ZMQ::Context, right.context
    assert_equal 3, left.send("a\x00\xff".b)
    assert_equal "a\x00\xff".b, right.receive.b
    assert_equal 0, right.send('')
    frame = String.new
    assert_equal 0, left.socket.recv_string(frame)
    assert_equal '', frame
  end

  def test_hash_payload_and_per_call_codecs
    left = track EZMQ::Pair.new(:bind, @options)
    right = track EZMQ::Pair.new(:connect, **@options)
    left.encode = -> m { m.fetch(:text) }
    assert_equal 4, left.send(text: 'sent')
    assert_equal 'SENT!', right.receive(decode: -> m { m.upcase }) { |m| m + '!' }
  end

  def test_push_pull_in_both_calling_styles
    puller = track EZMQ::Puller.new(@options)
    pusher = track EZMQ::Pusher.new(:connect, @options)
    assert_equal 2, pusher.send(42, { encode: -> n { n.to_s } })
    assert_equal 42, puller.receive({ decode: -> s { s.to_i } })
  end

  def test_request_forwards_options_and_yields_the_reply
    server = track EZMQ::Server.new(:bind, **@options)
    job = Thread.new do
      client = configure EZMQ::Client.new(@options)
      client.request(6, encode: -> n { n.to_s }, decode: -> s { s.to_i }) { |n| n * 2 }
    ensure
      client.socket.close if client
    end
    server.send((server.receive.to_i + 1).to_s)
    assert_equal 14, job.value
  ensure
    job.join if job
  end

  def test_publisher_topic_and_subscriber_options
    publisher = track EZMQ::Publisher.new(@options)
    subscriber = track EZMQ::Subscriber.new(@options.merge(topic: 'status'))
    assert_equal 9, publisher.send(42, topic: 'status', encode: -> n { n.to_s })
    assert_equal [42, 'status'], subscriber.receive(decode: -> s { s.to_i })
    assert subscriber.unsubscribe('status')
  end

  def test_invalid_mode_is_still_rejected
    assert_raises(ArgumentError) { EZMQ::Pusher.new(:invalid, @options) }
  end
end
