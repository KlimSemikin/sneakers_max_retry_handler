# Sneakers-Max-Retry-Handler

A modified max retry handler for RabbitMQ and [Sneakers](https://github.com/ruby-amqp/kicks/)

A small modification of Sneaker's built-in [Maxretry class](https://github.com/ruby-amqp/kicks/blob/main/lib/sneakers/handlers/maxretry.rb)
the replacement class is called ```SneakersMaxRetryHandler::Maxretry```
has the exact same logic, but you can pass arguments for handler created queues


# Installation

Include it in your Gemfile.

```ruby
gem 'sneakers_max_retry_handler'
```

Next install it with Bundler.

```bash
$ bundle install
```


# Use:

initialize your worker with the Maxretry handler, pass arguments for retry and error queues:

```ruby
class MyWorker
   from_queue 'audit_service', {
      handler: SneakersMaxRetryHandler::Maxretry,
      retry_setup: false,
      retry_arguments: { 'x-queue-type': 'quorum' },
      error_arguments: { 'x-queue-type': 'quorum' },
   }
end
```

## Retry setup

- `retry_setup` defaults to `true`. Set it to `false` to skip declaring retry and error queues, exchanges, and their bindings when a handler starts.
- `SneakersMaxRetryHandler::Maxretry.setup(channel, options)` declares shared resources before workers subscribe. Pass `retry_exchange`, `retry_error_exchange`, and `retry_requeue_exchange` explicitly. Use the same options for the workers.
- Set `retry_requeue_exchange: ''` to return expired messages through RabbitMQ's default exchange without an explicit queue binding. The routing key must match the destination queue name. With a named requeue exchange, the handler still binds the worker queue using `retry_routing_key` (default `#`).
