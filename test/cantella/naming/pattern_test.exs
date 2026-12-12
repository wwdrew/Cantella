defmodule Cantella.Naming.PatternTest do
  use ExUnit.Case, async: true

  alias Cantella.Naming.Pattern

  defp run(pattern, vars \\ %{}) do
    {:ok, nodes} = Pattern.parse(pattern)
    Pattern.render(nodes, vars)
  end

  test "variables, text and folders" do
    assert run("%albumartist%/%album%", %{"albumartist" => "Shining", "album" => "Blackjazz"}) ==
             "Shining/Blackjazz"

    assert run("%unknown%-x") == "-x"
  end

  test "line breaks are ignored and backslash escapes" do
    assert run("a\n b") == "a b"
    assert run("\\$if\\(1\\,2\\) 100\\%") == "$if(1,2) 100%"
  end

  test "conditionals and logic" do
    vars = %{"a" => "x", "n" => "3", "empty" => ""}
    assert run("$if(%a%,yes,no)", vars) == "yes"
    assert run("$if(%empty%,yes,no)", vars) == "no"
    assert run("$if(%empty%,yes)", vars) == ""
    assert run("$if2(%empty%,%missing%,%a%,z)", vars) == "x"
    assert run("$and(%a%,%n%)/$and(%a%,%empty%)/$or(%empty%,%n%)/$not(%empty%)", vars) == "1//1/1"
    assert run("$eq(%a%,x)$ne(%a%,x)", vars) == "1"
  end

  test "numbers" do
    vars = %{"t" => "3", "d" => "12"}
    assert run("$num(%t%,2) $num(%d%,1) $num(x,2)", vars) == "03 12 "
    assert run("$gt(%d%,9)|$gt(%t%,9)|$lt(%t%,9)|$gte(9,9)|$lte(10,9)", vars) == "1||1|1|"
  end

  test "variables, regular expressions and words, as Picard's" do
    vars = %{"artist" => "the young gods", "album" => "Second Nature (2023)"}
    assert run("$set(a,$title(%artist%))%a% | $get(a)", vars) == "The Young Gods | The Young Gods"
    assert run(~S"$rreplace(%album%,\\s\\\(.*\\\),)", vars) == "Second Nature"
    assert run(~S"$rsearch(%album%,\\d{4})", vars) == "2023"
    assert run("$substr(%album%,0,6) $substr(%album%,-6,)", vars) == "Second (2023)"
    assert run("$initials(%artist%)", vars) == "tyg"

    assert run("$swapprefix(%artist%) / $delprefix(%artist%)", vars) ==
             "young gods, the / young gods"

    # What one rendering stores, the next doesn't see.
    assert run("[%a%]", vars) == "[]"
  end

  test "text functions" do
    vars = %{"date" => "2010-01-25", "artist" => "the Beatles"}
    assert run("$left(%date%,4) $right(%date%,2) $len(%date%)", vars) == "2010 25 10"
    assert run("$upper(%artist%) $lower(ABC)", vars) == "THE BEATLES abc"
    assert run("$replace(%artist%,the ,)", vars) == "Beatles"
    assert run("[$trim(  x  )][$trim(--x--,-)]") == "[x][x]"

    assert run("$firstalphachar(%artist%) $firstalphachar(2Pac) $firstalphachar(2Pac,0-9)", vars) ==
             "T # 0-9"

    assert run("a$noop(a comment)b") == "ab"
  end

  test "nesting, like Picard's default disc prefix" do
    pattern =
      "$if($gt(%totaldiscs%,1),$if($gt(%totaldiscs%,9),$num(%discnumber%,2),%discnumber%)-,)"

    assert run(pattern, %{"totaldiscs" => "2", "discnumber" => "1"}) == "1-"
    assert run(pattern, %{"totaldiscs" => "12", "discnumber" => "3"}) == "03-"
    assert run(pattern, %{"totaldiscs" => "1", "discnumber" => "1"}) == ""
  end

  test "commas and parentheses outside functions are text" do
    assert run("Shut Up, You (Live)") == "Shut Up, You (Live)"
  end

  test "mistakes are reported, never dropped" do
    assert {:error, "$foo isn't supported"} = Pattern.parse("$foo(x)")
    assert {:error, "A function is missing its \")\""} = Pattern.parse("$if(a,b")
    assert {:error, "A variable is missing its closing \"%\""} = Pattern.parse("%album")
    assert {:error, _} = Pattern.parse("cost $5")
  end
end
