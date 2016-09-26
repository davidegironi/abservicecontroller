using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Data;
using System.Diagnostics;
using System.Linq;
using System.ServiceProcess;
using System.Text;

namespace AB.Service.Controller.Service
{
    public partial class ServiceMain : AB.Service.ABServiceBase
    {
        public ServiceMain()
        {
            ServiceWorker serviceWorker = new ServiceWorker();
            ServiceManager = new AB.Service.ABServiceManager(60, () => serviceWorker.Do());

            InitializeComponent();
        }
    }
}
