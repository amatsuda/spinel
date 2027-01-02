# ...whose class has an each or a lazy of its own
class E < Range
  def each
    yield 7
    yield 8
  end
end
class L < Range
  def lazy = [:mine]
end
p E.new(1, 3).lazy.map { |x| x * 2 }.to_a, L.new(1, 3).lazy
