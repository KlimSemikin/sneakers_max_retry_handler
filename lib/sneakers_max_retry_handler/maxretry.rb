require 'json'
require 'time'

module SneakersMaxRetryHandler
  # By default each worker declares its own retry and error queues.
  # For shared queues call setup once and pass retry_setup: false to the workers.
  # An empty retry_requeue_exchange returns messages by their original routing key
  # through the default exchange, so the key must match the destination queue name.
  class Maxretry
    def initialize(channel, queue, opts)
      @worker_queue_name = queue.name
      @channel = channel
      @max_retries = opts[:retry_max_times] || 5

      error_name = opts[:retry_error_exchange] || "#{queue.name}-error"
      requeue_name = opts[:retry_requeue_exchange] || "#{queue.name}-retry-requeue"

      if opts.fetch(:retry_setup, true)
        @error_exchange = self.class.setup(channel, opts.merge(
          retry_exchange: opts[:retry_exchange] || "#{queue.name}-retry",
          retry_error_exchange: error_name,
          retry_requeue_exchange: requeue_name
        ))
      else
        @error_exchange = channel.exchange(error_name, type: 'topic', no_declare: true)
      end

      queue.bind(requeue_name, routing_key: opts[:retry_routing_key] || '#') unless requeue_name.empty?
    end

    # Declare shared resources once on a long-lived channel before subscribing.
    def self.setup(channel, opts)
      retry_name = opts.fetch(:retry_exchange)
      error_name = opts.fetch(:retry_error_exchange)
      requeue_name = opts.fetch(:retry_requeue_exchange)
      durable = opts.fetch(:queue_options, {}).fetch(:durable, false)

      retry_exchange = channel.exchange(retry_name, type: 'topic', durable: durable)
      error_exchange = channel.exchange(error_name, type: 'topic', durable: durable)
      channel.exchange(requeue_name, type: 'topic', durable: durable) unless requeue_name.empty?

      retry_arguments = {
        'x-dead-letter-exchange': requeue_name,
        'x-message-ttl': opts[:retry_timeout] || 60_000,
        **(opts[:retry_arguments] || {})
      }
      channel.queue(retry_name, durable: durable, arguments: retry_arguments).bind(retry_exchange, routing_key: '#')
      channel.queue(error_name, durable: durable, arguments: opts[:error_arguments] || {}).bind(error_exchange, routing_key: '#')

      error_exchange
    end

    def self.configure_queue(name, opts)
      retry_name = opts[:retry_exchange] || "#{name}-retry"
      options = opts.fetch(:queue_options, {})
      arguments = (options[:arguments] || {}).transform_keys(&:to_sym)
      options.merge(arguments: { 'x-dead-letter-exchange': retry_name }.merge(arguments))
    end

    def acknowledge(hdr, _props, _msg)
      @channel.acknowledge(hdr.delivery_tag, false)
    end

    def reject(hdr, props, msg, requeue = false)
      return @channel.reject(hdr.delivery_tag, true) if requeue

      handle_retry(hdr, props, msg, :reject)
    end

    def error(hdr, props, msg, err)
      handle_retry(hdr, props, msg, err)
    end

    def noop(_hdr, _props, _msg)
    end

    private

    def handle_retry(hdr, props, msg, reason)
      attempts = failure_count(props[:headers]) + 1
      if attempts <= @max_retries
        Sneakers.logger.info { "#{log_prefix} msg=retrying, count=#{attempts}, headers=#{props[:headers]}" }
        return @channel.reject(hdr.delivery_tag, false)
      end

      Sneakers.logger.info { "#{log_prefix} msg=failing, retry_count=#{attempts}, reason=#{reason}" }
      @error_exchange.publish(
        msg,
        routing_key: hdr.routing_key,
        headers: { retry_info: retry_info(props, attempts, reason).to_json }
      )
      acknowledge(hdr, props, msg)
    end

    def failure_count(headers)
      Array(headers&.dig('x-death')).sum do |death|
        death['queue'] == @worker_queue_name ? death.fetch('count', 1) : 0
      end
    end

    def retry_info(props, attempts, reason)
      properties = props.to_hash.dup
      if properties[:headers]
        properties[:headers] = properties[:headers].dup
        previous = properties[:headers].delete('retry_info')
      end

      failure = {
        error: reason.to_s,
        num_attempts: attempts,
        failed_at: Time.now.iso8601,
        properties: properties
      }
      if reason.is_a?(Exception)
        failure[:error_class] = reason.class.to_s
        failure[:error_message] = reason.to_s
        failure[:backtrace] = reason.backtrace.take(10) if reason.backtrace
      end

      return failure unless previous

      [failure, *retry_history(previous)]
    end

    def retry_history(previous)
      history = JSON.parse(previous)
      history.is_a?(Array) ? history : [history]
    rescue JSON::ParserError, TypeError
      [{ error: 'Failed to parse retry info' }]
    end

    def log_prefix
      "Maxretry handler [queue=#{@worker_queue_name}]"
    end
  end
end
