#region License
// Copyright (c) 2013 AvioBrain
//                    Davide Gironi
//
// Please refer to LICENSE file for licensing information.
#endregion

using System;
using System.Collections.Generic;
using System.Configuration;
using System.Data;
using System.Data.SQLite;
using System.IO;
using System.Linq;
using System.Net.Mail;
using System.ServiceProcess;

namespace AB.Service.Controller.Service
{
#if NETFRAMEWORK
    public class ServiceWorker
#else
    public class ServiceWorker : AB.Service.ABServiceBase
#endif
    {
        private readonly log4net.ILog log = null;

        private readonly string servicesSQLITE = "";

        private readonly string SMTP_host = "";
        private readonly int SMTP_port = 0;
        private readonly string SMTP_from = "";
        private readonly string SMTP_username = "";
        private readonly string SMTP_password = "";
        private readonly bool SMTP_enablessl = false;

        public ServiceWorker()
        {
            //set current working directory and load logger files
            Directory.SetCurrentDirectory(System.IO.Path.GetDirectoryName(System.Reflection.Assembly.GetExecutingAssembly().Location));
            log4net.Config.XmlConfigurator.Configure(new FileInfo("Config.log4net"));
            log = log4net.LogManager.GetLogger("MainLogger");

            servicesSQLITE = ConfigurationManager.AppSettings["ServicesSQLITE"];

            SMTP_host = ConfigurationManager.AppSettings["SMTP_host"];
            SMTP_port = Convert.ToInt16(ConfigurationManager.AppSettings["SMTP_port"]);
            SMTP_from = ConfigurationManager.AppSettings["SMTP_from"];
            SMTP_username = ConfigurationManager.AppSettings["SMTP_username"];
            SMTP_password = ConfigurationManager.AppSettings["SMTP_password"];
            SMTP_enablessl = Convert.ToBoolean(ConfigurationManager.AppSettings["SMTP_enablessl"]);

#if !NETFRAMEWORK
            ServiceManager = new AB.Service.ABServiceManager(60, Do);
#endif
        }

        public void Do()
        {
            //we are here every seconds, if this service is not already running
            log.Info("starting...");

            if (!File.Exists(servicesSQLITE))
            {
                CreateDataBase();

                log.Error("Error: can not find Services DB, created a new one");
                return;
            }

            try
            {
                SQLiteConnection sqlite_conn = new SQLiteConnection("Data Source=\"" + servicesSQLITE + "\";Version=3;");
                sqlite_conn.Open();

                SQLiteCommand sqlite_cm1 = null;
                SQLiteCommand sqlite_cm2 = null;
                SQLiteDataReader sqlite_rd1 = null;

                sqlite_cm1 = new SQLiteCommand();
                sqlite_cm1 = sqlite_conn.CreateCommand();
                sqlite_cm1.CommandType = CommandType.Text;
                sqlite_cm1.CommandText = @"SELECT * FROM services";
                sqlite_rd1 = sqlite_cm1.ExecuteReader();
                while (sqlite_rd1.Read())
                {
                    int current_id = 0;
                    string servicename = "";
                    ServiceControllerStatus servicestatus = ServiceControllerStatus.Running;
                    bool mailsent = false;
                    bool docheck = false;
                    List<string> dest = new List<string>();
                    try
                    {
                        //get value for the selected service
                        current_id = Convert.ToInt32(sqlite_rd1["services_id"].ToString());
                        servicename = sqlite_rd1["services_name"].ToString();
                        servicestatus = (Convert.ToInt16(sqlite_rd1["services_status"].ToString()) == 1 ? ServiceControllerStatus.Running : ServiceControllerStatus.Stopped);
                        mailsent = (Convert.ToInt16(sqlite_rd1["services_mailsent"].ToString()) == 1 ? true : false);
                        docheck = (Convert.ToInt16(sqlite_rd1["services_enabled"].ToString()) == 1 ? true : false);
                        dest = new List<string>(sqlite_rd1["services_maildests"].ToString().Split(';'));
                    }
                    catch
                    {
                        log.Error("Error: reading rows from database");
                        continue;
                    }

                    if (docheck)
                    {
                        //check runtime values for the service
                        if (IsService(servicename))
                        {
                            if (GetServiceStatus(servicename) != null)
                            {
                                ServiceControllerStatus current_servicestatus = (ServiceControllerStatus)GetServiceStatus(servicename);
                                if (current_servicestatus != servicestatus)
                                {
                                    if (!mailsent)
                                    {
                                        //send advice email
                                        string errormessage = "Service \"" + servicename + "\" should be '" + servicestatus.ToString() + "' but it is '" + current_servicestatus.ToString() + "'";
                                        SendAdviceMail(dest.ToArray(), errormessage);
                                        log.Info("Sending mail for service \"" + servicename + "\": " + errormessage);

                                        //update mailsent value
                                        sqlite_cm2 = new SQLiteCommand();
                                        sqlite_cm2 = sqlite_conn.CreateCommand();
                                        sqlite_cm2.CommandType = CommandType.Text;
                                        sqlite_cm2.CommandText = @"UPDATE services SET services_mailsent = 1 WHERE services_id = @services_id";
                                        sqlite_cm2.Parameters.Add("@services_id", DbType.Int32).Value = current_id;
                                        sqlite_cm2.ExecuteNonQuery();
                                        sqlite_cm2.Dispose();
                                    }
                                }
                                else
                                {
                                    //reset the mailsent value if this is the first time the service has changed
                                    if (mailsent)
                                    {
                                        log.Info("Reset mailsent status for service \"" + servicename + "\"");

                                        //update mailsent value
                                        sqlite_cm2 = new SQLiteCommand();
                                        sqlite_cm2 = sqlite_conn.CreateCommand();
                                        sqlite_cm2.CommandType = CommandType.Text;
                                        sqlite_cm2.CommandText = @"UPDATE services SET services_mailsent = 0 WHERE services_id = @services_id";
                                        sqlite_cm2.Parameters.Add("@services_id", DbType.Int32).Value = current_id;
                                        sqlite_cm2.ExecuteNonQuery();
                                        sqlite_cm2.Dispose();
                                    }
                                }
                            }
                        }
                        else
                        {
                            if (!mailsent)
                            {
                                //send advice email
                                string errormessage = "Service \"" + servicename + "\" seems not to be installed";
                                SendAdviceMail(dest.ToArray(), errormessage);
                                log.Info("Sending mail for service \"" + servicename + "\": " + errormessage);

                                //update mailsent value
                                sqlite_cm2 = new SQLiteCommand();
                                sqlite_cm2 = sqlite_conn.CreateCommand();
                                sqlite_cm2.CommandType = CommandType.Text;
                                sqlite_cm2.CommandText = @"UPDATE services SET services_mailsent = 1 WHERE services_id = @services_id";
                                sqlite_cm2.Parameters.Add("@services_id", DbType.Int32).Value = current_id;
                                sqlite_cm2.ExecuteNonQuery();
                                sqlite_cm2.Dispose();
                            }
                        }
                    }
                }
                sqlite_rd1.Dispose();
                sqlite_cm1.Dispose();

                sqlite_conn.Close();
            }
            catch
            {
                log.Error("Error: main error");
                return;
            }

        }

        /// <summary>
        /// send an advice email
        /// </summary>
        /// <param name="destmailList"></param>
        /// <param name="errorMessage"></param>
        private void SendAdviceMail(string[] destmailList, string errorMessage)
        {
            try
            {
                if (destmailList.Count() > 0)
                {
                    //try to send mail
                    MailMessage mail = new MailMessage();

                    SmtpClient SmtpServer = new SmtpClient(SMTP_host);
                    SmtpServer.Port = SMTP_port;

                    mail.From = new MailAddress(SMTP_from);
                    SmtpServer.Credentials = new System.Net.NetworkCredential(SMTP_username, SMTP_password);
                    if (SMTP_enablessl)
                        SmtpServer.EnableSsl = true;

                    mail.Body = "";
                    foreach (string s in destmailList)
                        mail.To.Add(s);
                    mail.Subject = "Service Controller Advice";
                    mail.Body += "Service Controller Advice" + Environment.NewLine;
                    mail.Body += Environment.NewLine;
                    mail.Body += errorMessage += Environment.NewLine;
                    mail.Body += Environment.NewLine;
                    mail.Body += "This message is a PRIVATE communication. This message and all attachments are a private communication and may be confidential or protected by privilege. If you are not the intended recipient, you are hereby notified that any disclosure, copying, distribution or use of the information contained in or attached to this message is strictly prohibited. Please notify the sender of the delivery error by replying to this message, and then delete it from your system. Thank you";

                    SmtpServer.Send(mail);
                }
                else
                {
                    log.Error("Error: sending mail, found no receiver");
                }
            }
            catch
            {
                log.Error("Error: sending mail");
            }
        }

        /// <summary>
        /// Check if is Service
        /// </summary>
        /// <param name="servicename"></param>
        /// <returns></returns>
        private bool IsService(string servicename)
        {
            bool isservice = false;
            try
            {
                string servicestatus = string.Empty;
                ServiceController cs = new ServiceController();
                cs.ServiceName = servicename;
                cs.Status.ToString();
                isservice = true;
            }
            catch { }
            return isservice;
        }

        /// <summary>
        /// Get the Service Status
        /// </summary>
        /// <param name="servicename"></param>
        /// <returns></returns>
        private Nullable<ServiceControllerStatus> GetServiceStatus(string servicename)
        {
            try
            {
                ServiceController cs = new ServiceController();
                cs.ServiceName = servicename;
                return cs.Status;
            }
            catch
            {
                return null;
            }
        }

        /// <summary>
        /// Create the main Database
        /// </summary>
        private void CreateDataBase()
        {
            try
            {
                SQLiteConnection.CreateFile(servicesSQLITE);
                SQLiteConnection sqlite_conn = new SQLiteConnection("Data Source=\"" + servicesSQLITE + "\";Version=3;");
                sqlite_conn.Open();

                SQLiteCommand sqlite_cm1 = null;
                sqlite_cm1 = sqlite_conn.CreateCommand();
                sqlite_cm1.CommandType = CommandType.Text;
                sqlite_cm1.CommandText = @"
CREATE TABLE services( 
    services_id INTEGER PRIMARY KEY AUTOINCREMENT,
    services_name VARCHAR( 256 ) NOT NULL,
    services_status TINYINT NOT NULL,
    services_maildests TEXT NOT NULL,
    services_mailsent TINYINT NOT NULL,
    services_enabled TINYINT NOT NULL 
);";
                sqlite_cm1.ExecuteNonQuery();
                sqlite_cm1.Dispose();

                sqlite_conn.Close();
            }
            catch { }
        }
    }
}
