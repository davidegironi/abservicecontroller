#if NETFRAMEWORK
using System.ServiceProcess;
#else
using AB.Service;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;
using System.Diagnostics;
#endif
using System;

namespace AB.Service.Controller.Service
{
    static class Program
    {
        /// <summary>
        /// The main entry point for the application.
        /// </summary>
        static void Main(string[] args)
        {
#if NETFRAMEWORK
            if (Environment.UserInteractive)
                ABServiceConsole.ConsoleApp(args, System.Reflection.Assembly.GetExecutingAssembly().Location, new ServiceMain());

            ServiceBase[] servicesToRun =
            {
                new ServiceMain()
            };
            ServiceBase.Run(servicesToRun);
#else
            using (var host = Host.CreateDefaultBuilder(args)
                .UseWindowsService()
                .ConfigureServices((hostContext, services) =>
                {
                    services.AddSingleton<ServiceWorker>();
                    services.AddHostedService(provider => provider.GetRequiredService<ServiceWorker>());
                })
                .Build())
            {
                if (Environment.UserInteractive)
                {
                    using (var process = Process.GetCurrentProcess())
                    {
                        var serviceLocation = process.MainModule.FileName;
                        ABServiceConsole.ConsoleApp(args, serviceLocation, host.Services.GetRequiredService<ServiceWorker>());
                    }
                    return;
                }

                host.Run();
            }
#endif
        }
    }
}
