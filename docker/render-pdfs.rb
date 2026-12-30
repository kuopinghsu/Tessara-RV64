require 'fileutils'
require 'tmpdir'

output = File.expand_path(ARGV.fetch(0))
sources = ARGV.drop(1)
FileUtils.mkdir_p(output)

Dir.mktmpdir('.render-', output) do |staging|
  system('asciidoctor-pdf', '--failure-level', 'WARN', '-D', staging, *sources, exception: true)
  fallback = nil

  sources.each do |source|
    name = File.basename(source, '.adoc') + '.pdf'
    pdf = File.join(staging, name)
    destination = File.join(output, name)

    begin
      File.rename(pdf, destination)
    rescue Errno::EACCES, Errno::EPERM, Errno::EBUSY
      raise unless File.file?(destination)

      warn "Could not replace #{destination.delete_prefix('/work/')} while it is in use."
      fallback ||= Dir.mktmpdir('updated-', output)
      destination = File.join(fallback, name)
      File.rename(pdf, destination)
    end

    puts "Generated #{destination.delete_prefix('/work/')}"
  end
end
