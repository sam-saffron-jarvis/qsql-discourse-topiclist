# frozen_string_literal: true
require_relative "adapter"
require_relative "../bench"
require_relative "measure"
require_relative "redis_proof"
QsqlTopicListMeasure.main(ARGV)
