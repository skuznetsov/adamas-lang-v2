module CaseWhileCallbackProbe
  private class Scanner
    private def scan
      invoke do
        while true
          case 1
          when 1
            break
          end
        end
      end
    end
  end
end
