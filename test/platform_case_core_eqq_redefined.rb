# A program that redefines a core `===` decides a `case` on the platform
# when it runs, as a redefined `==` leaves an engine guard to run time.
class String
  def ===(other) = false
end

case RUBY_PLATFORM
when RUBY_PLATFORM then p :when
else p :else
end
