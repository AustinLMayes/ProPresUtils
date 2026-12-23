module TextClean
  LOOKALIKES = "АВЕКМНОРСТХаеорсух"
  LETTERS = "ABEKMHOPCTXaeopcyx"
  HIDDEN = /[\u0080-\u0084\u0086-\u009f\u00ad\u200b-\u200f\u2060-\u2064\ufeff]/

  module_function

  def clean(text)
    text.tr(LOOKALIKES, LETTERS).gsub(HIDDEN, "")
  end
end
